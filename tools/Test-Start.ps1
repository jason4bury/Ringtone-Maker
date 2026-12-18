<#
    Test start (not in the release). Run from Source, with a test data folder whose settings.json points
    MusicFolder at a folder of made-up songs and OutputFolder at a test folder:
        $env:RM_SELFTEST = (Resolve-Path .\tools\Test-Start.ps1); $env:RM_DATA_DIR = '<a test data folder>'
        powershell -NoProfile -STA -File .\src\Ringtone-Maker.ps1
    Dot-sourced by the app just before its window shows. Checks the time helpers, waits for the song list,
    searches it, opens the first song, waits for its waveform, moves the marks, plays the selection for
    a moment, saves an iPhone and an Android ringtone (no Save box), checks them with ffprobe, saves
    pictures of the window to the data folder, logs what happened (TEST lines in the log), then closes.
    Set RM_TEST_KEEP=1 to leave the window open at the end.
#>
$script:TestStep = 0
$script:TestT0 = Get-Date
function Save-TestShot([string]$Name) {
    $c = $script:Window.Content
    $w = [int]$c.ActualWidth; $h = [int]$c.ActualHeight
    $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($c)
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create((Join-Path $script:DataDir $Name)); $enc.Save($fs); $fs.Close()
    Write-AppLog "TEST picture saved: $Name"
}
function Show-TestDialog([scriptblock]$Open, [string]$Name) {
    <# Opens a dialog, saves a picture of it a second later and closes it. #>
    $script:TestShotName = $Name
    $dt = New-Object Windows.Threading.DispatcherTimer
    $dt.Interval = [TimeSpan]::FromMilliseconds(900)
    $dt.Add_Tick({
            $this.Stop()
            try {
                $w = @($script:Window.OwnedWindows)[0]
                $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$w.ActualWidth), ([int]$w.ActualHeight), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
                $rtb.Render($w)
                $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
                $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
                $fs = [IO.File]::Create((Join-Path $script:DataDir $script:TestShotName)); $enc.Save($fs); $fs.Close()
                Test-Check "Dialog opens: $script:TestShotName" $true $w.Title
                $w.Close()
            } catch { Test-Check "Dialog opens: $script:TestShotName" $false $_.Exception.Message }
        })
    $dt.Start()
    try { & $Open } catch { Test-Check "Dialog opens: $Name" $false $_.Exception.Message }
}
function Test-Check([string]$What, [bool]$Ok, [string]$Detail = '') {
    $script:TestFails += [int](-not $Ok)
    Write-AppLog ("TEST {0}: {1}{2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $What, $(if ($Detail) { " ($Detail)" } else { '' }))
}
function Get-TestDuration([string]$Path) {
    $probe = Join-Path (Split-Path -Parent $script:FFmpeg) 'ffprobe.exe'
    if (-not (Test-Path -LiteralPath $probe)) { $c = Get-Command ffprobe.exe -ErrorAction SilentlyContinue; if ($c) { $probe = $c.Source } }
    $out = & $probe -v error -show_entries 'format=duration,format_name:stream=codec_name' -of 'default=nw=1' $Path 2>&1
    return ($out -join ' ')
}
$script:TestFails = 0
$script:Window.Add_ContentRendered({
        Write-AppLog ("TEST window {0:0} x {1:0} at {2:0},{3:0}, SizeVersion {4}" -f $script:Window.ActualWidth, $script:Window.ActualHeight, $script:Window.Left, $script:Window.Top, $script:Settings.SizeVersion)
        # The time helpers.
        Test-Check 'Format-Time 83.44' ((Format-Time 83.44) -eq '1:23.4') (Format-Time 83.44)
        Test-Check 'Format-Time 59.96' ((Format-Time 59.96) -eq '1:00.0') (Format-Time 59.96)
        Test-Check 'ConvertFrom-TimeText 1:23.4' ([Math]::Abs((ConvertFrom-TimeText '1:23.4') - 83.4) -lt 0.001)
        Test-Check 'ConvertFrom-TimeText 30' ((ConvertFrom-TimeText '30') -eq 30)
        Test-Check 'ConvertFrom-TimeText abc is null' ($null -eq (ConvertFrom-TimeText 'abc'))
        Test-Check 'Get-CleanTitle' ((Get-CleanTitle 'C:\x\03 - Song Name.mp3') -eq 'Song Name') (Get-CleanTitle 'C:\x\03 - Song Name.mp3')
        Test-Check 'Get-SafeName' ((Get-SafeName 'A: B?/C') -eq 'A BC') (Get-SafeName 'A: B?/C')
        $t = New-Object Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(500)
        $t.Add_Tick({
                $script:TestStep++
                try {
                    $ui = $script:UI
                    switch ($script:TestStep) {
                        4 {
                            Test-Check 'Song list read' ($script:SongRows.Count -ge 1) "$($script:SongRows.Count) songs"
                            Save-TestShot 'test-start.png'
                            $ui.TxtSearch.Text = 'chimes'
                        }
                        5 {
                            Test-Check 'Search finds one' (@($ui.LstSongs.ItemsSource).Count -eq 1) "$(@($ui.LstSongs.ItemsSource).Count) shown"
                            $ui.TxtSearch.Clear()
                            $first = @($ui.LstSongs.ItemsSource) | Where-Object { $_.Name -like '*Sunrise*' } | Select-Object -First 1
                            if (-not $first) { $first = @($ui.LstSongs.ItemsSource)[0] }
                            $ui.LstSongs.SelectedItem = $first
                        }
                        10 {
                            $s = $script:Song
                            Test-Check 'Song read by FFmpeg' ([bool]($s -and $s.Ready)) "seconds $($s.Seconds), peaks $($s.Peaks.Length), title '$($s.Title)', artist '$($s.Artist)'"
                            Test-Check 'Waveform drawn' ([bool]$ui.WaveAll.Data -and -not $ui.WaveAll.Data.IsEmpty())
                            Test-Check 'Default part 0-30' ($script:Sel.Start -eq 0 -and $script:Sel.End -eq 30) "$($script:Sel.Start)-$($script:Sel.End)"
                            Set-Selection 20 38.5
                            $ui.SldFadeIn.Value = 1; $ui.SldFadeOut.Value = 2
                            Test-Check 'Boxes show the marks' ($ui.TxtStart.Text -eq '0:20.0' -and $ui.TxtEnd.Text -eq '0:38.5' -and $ui.TxtLength.Text -eq '0:18.5') "$($ui.TxtStart.Text) $($ui.TxtEnd.Text) $($ui.TxtLength.Text)"
                            $ui.TxtLength.Text = '25'; Set-MarkFromBox 'Length'
                            Test-Check 'Typing a length moves the end' ([Math]::Abs($script:Sel.End - 45) -lt 0.01) "$($script:Sel.End)"
                            Move-Mark 'Start' -0.1
                            Test-Check 'Nudge start' ([Math]::Abs($script:Sel.Start - 19.9) -lt 0.01) "$($script:Sel.Start)"
                            Set-Selection 50 40 'End'
                            Test-Check 'End never before start' ($script:Sel.End -ge $script:Sel.Start + 0.49) "$($script:Sel.Start)-$($script:Sel.End)"
                            Set-Selection 20 45
                            Start-Play $script:Sel.Start 'Selection'
                        }
                        14 {
                            Test-Check 'Playing the selection' ($script:Playing -and $script:PlayHead -gt 20.3) "play line $($script:PlayHead), volume $([Math]::Round($script:Player.Volume, 2))"
                            Save-TestShot 'test-playing.png'
                            Stop-Play
                            Set-MarkAtPlayLine 'End'
                            Test-Check 'Set end at play line' ([Math]::Abs($script:Sel.End - $script:PlayHead) -lt 0.05) "end $($script:Sel.End), line $($script:PlayHead)"
                            Set-Selection 20 45
                            $ui.RbIphone.IsChecked = $true
                            $script:TestOut1 = Join-Path (Get-OutputFolder) 'Test iPhone.m4r'
                            Save-Ringtone -Target $script:TestOut1
                        }
                        20 {
                            Test-Check 'iPhone ringtone saved' (Test-Path -LiteralPath $script:TestOut1) (Get-TestDuration $script:TestOut1)
                            $ui.RbAndroid.IsChecked = $true; $ui.ChkLouder.IsChecked = $true
                            $script:TestOut2 = Join-Path (Get-OutputFolder) 'Test Android.mp3'
                            Save-Ringtone -Target $script:TestOut2
                        }
                        26 {
                            Test-Check 'Android ringtone saved' (Test-Path -LiteralPath $script:TestOut2) (Get-TestDuration $script:TestOut2)
                            Test-Check 'Both listed in Ringtones made' ($script:MadeRows.Count -ge 2) "$($script:MadeRows.Count) listed"
                            Test-Check 'ringtones.json written' (Test-Path -LiteralPath $script:MadePath)
                            Test-Check 'No .part files left' (-not (Get-ChildItem -LiteralPath (Get-OutputFolder) -Filter '*.part' -ErrorAction SilentlyContinue))
                            $ui.RbIphone.IsChecked = $true; $ui.ChkLouder.IsChecked = $false
                            Set-Selection 31.5 52.0
                            $ui.LstMade.SelectedIndex = 0
                            $script:TestM4r = $script:MadeRows | Where-Object { $_.Path -like '*.m4r' } | Select-Object -First 1
                            Write-AppLog "TEST program for .m4r: '$([RingtoneMaker.Assoc]::Program('.m4r'))', .mp3: '$([RingtoneMaker.Assoc]::Program('.mp3'))'"
                            Start-MadePlay $script:TestM4r
                        }
                        29 {
                            $pos = $script:MadePlayer.Position.TotalSeconds
                            Test-Check 'iPhone .m4r ringtone plays' ([bool]$script:TestM4r.Playing -and $pos -gt 0.3) "position $pos, status '$($ui.TxtStatus.Text)'"
                            Test-Check 'Played from a .m4a copy in %TEMP%' ([bool](Get-ChildItem -LiteralPath $script:PlayTemp -Filter 'ringtone-*.m4a' -ErrorAction SilentlyContinue))
                            Stop-MadePlay
                            Set-Status 'Drag the S and E marks over the part you want, then click Play selection to hear it.'
                            $script:PlayHead = 36.2; Update-PlayLine
                            $ui.LstMade.SelectedIndex = -1
                        }
                        30 { Save-TestShot 'test-main.png' }
                        31 {
                            $this.Stop()
                            Show-TestDialog { Show-Settings } 'test-settings.png'
                            Show-TestDialog { Show-About -Owner $script:Window } 'test-about.png'
                            Show-TestDialog { Show-Help } 'test-help.png'
                            Show-TestDialog { [void](Show-AppMessage 'A test message in the app''s own look.' -Title 'Test' -YesText 'OK' -NoText 'Cancel') } 'test-message.png'
                            $this.Start()
                        }
                        32 {
                            Write-AppLog ("TEST done in {0:0}s, {1} failed" -f ((Get-Date) - $script:TestT0).TotalSeconds, $script:TestFails)
                            $this.Stop()
                            if (-not $env:RM_TEST_KEEP) { $script:Window.Close() }
                        }
                    }
                } catch { $script:TestFails++; Write-AppLog "TEST step $($script:TestStep) failed: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" }
            })
        $t.Start()
    })

-- Only start a command in the new tab. Never send text to a pre-existing TTY.
on run argv
    set launcher to quoted form of (item 1 of argv)
    set driver to quoted form of "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"
    set sock to quoted form of (item 2 of argv)
    tell application "Terminal"
        if not running then
            do script launcher
            activate
            return
        end if
        if (count of windows) is 0 then
            do script launcher
            activate
            return
        end if
        activate
        set win to front window
        set winID to id of win
        set previousTTYs to tty of every tab of win
        set previousCount to count of tabs of win
        set activeTTY to tty of selected tab of win
    end tell
    set params to "{\"app\":\"com.apple.Terminal\",\"window_id\":" & winID & ",\"session\":\"voce-launch\",\"delivery_mode\":\"foreground\",\"steps\":[{\"hotkey\":{\"keys\":[\"cmd\",\"t\"]}}]}"
    set useDriver to false
    try
        do shell script driver & " status --socket " & sock
        set useDriver to true
    end try
    tell application "Terminal"
        if (id of front window is not winID) or (tty of selected tab of front window is not activeTTY) then error "Terminal window changed"
    end tell
    if useDriver then
        do shell script driver & " call --socket " & sock & " run_steps " & quoted form of params
    else
        tell application "System Events"
            if frontmost of process "Terminal" is not true then error "Terminal is not in front"
            keystroke "t" using command down
        end tell
    end if
    repeat 50 times
        delay 0.1
        tell application "Terminal"
            if (id of front window) is not winID then error "Window changed"
            if (count of tabs of front window) is (previousCount + 1) then
                set targetTab to selected tab of front window
                set newTTY to tty of targetTab
                if newTTY is not "" and newTTY is not in previousTTYs and not busy of targetTab then
                    delay 0.15
                    if (id of front window) is not winID or (tty of selected tab of front window) is not newTTY then error "Tab changed"
                    if (count of tabs of front window) is not (previousCount + 1) or busy of targetTab then error "Tab busy"
                    do script launcher in targetTab
                    return
                end if
            end if
        end tell
    end repeat
    error "No new Terminal tab"
end run

-- Only start a command in the new tab. Never send text to a pre-existing TTY.
on allTTYs()
    set found to {}
    tell application "Terminal"
        repeat with w in windows
            set devices to tty of every tab of w
            repeat with device in devices
                set t to contents of device
                if t is not "" and t is not in found then set end of found to t
            end repeat
        end repeat
    end tell
    return found
end allTTYs

-- Arguments: the command to start, the driver's socket, --nuova. A locked Mac takes no keystrokes, so there is no
-- Command-T: Voce then gives no socket, and the command starts in a window of its own.
on run argv
    set launcher to quoted form of (item 1 of argv)
    if (count of argv) > 2 then set launcher to launcher & " " & quoted form of (item 3 of argv)
    set driver to quoted form of "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"
    set sock to quoted form of (item 2 of argv)
    tell application "Terminal"
        if not running then
            do script launcher
            activate
            return
        end if
        if (count of windows) is 0 or item 2 of argv is "" then
            do script launcher
            activate
            return
        end if
        activate
        set win to front window
        set winID to id of win
        set previousTTYs to my allTTYs()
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
    -- A new tab may have its own window ID. Check device identity across
    -- all windows, including windows that were in the background.
    repeat 50 times
        delay 0.1
        tell application "Terminal"
            set targetTab to selected tab of front window
            set newTTY to tty of targetTab
            set fresh to newTTY starts with "/dev/tty" and newTTY is not in previousTTYs
            set occupied to busy of targetTab
            if fresh and not occupied then
                delay 0.15
                set currentTTYs to my allTTYs()
                if (count of currentTTYs) is not ((count of previousTTYs) + 1) then error "Unexpected tab count"
                repeat with original in previousTTYs
                    if (contents of original) is not in currentTTYs then error "Terminal tabs changed"
                end repeat
                if (tty of selected tab of front window) is not newTTY then error "Tab changed"
                if (tty of targetTab) is not newTTY or busy of targetTab then error "Tab busy"
                do script launcher in targetTab
                return "Verified new Terminal tab"
            end if
        end tell
    end repeat
    error "No new Terminal tab. Driver=" & (useDriver as text) & ", fresh=" & (fresh as text) & ", busy=" & (occupied as text)
end run

-- Open MSG as Text.app
-- A thin launcher: hands opened .msg files to ~/.local/bin/msg-to-text.py,
-- which parses the email and shows it as plain text in a NEW UNTITLED
-- TextEdit window (nothing is written to disk).

on open theFiles
	set scriptPath to (POSIX path of (path to home folder)) & ".local/bin/msg-to-text.py"
	repeat with f in theFiles
		do shell script "/usr/bin/python3 " & quoted form of scriptPath & " " & quoted form of (POSIX path of f)
	end repeat
end open

on run
	display dialog "This app opens Outlook .msg files as plain text in TextEdit — nothing is saved to disk. Double-click a .msg file (once this app is its default), or drop one onto this app." buttons {"OK"} default button "OK" with title "Open MSG as Text"
end run

-- Optional, for people who also use Hookmark (umark does not need it).
-- Hookmark › Settings › Scripts › Roam Research › Get Name
set umark to POSIX path of (path to home folder) & "Applications/umark.app/Contents/MacOS/umark"
set md to do shell script quoted form of umark & " roam"
-- "[title](url)" -> title
set AppleScript's text item delimiters to "]("
set t to text item 1 of md
set AppleScript's text item delimiters to ""
return text 2 thru -1 of t

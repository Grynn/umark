-- Optional, for people who also use Hookmark (umark does not need it).
-- Hookmark › Settings › Scripts › Roam Research (com.roam-research.desktop-app) › Get Address
-- Returns "[title](url)" for the block being edited or highlighted in Roam,
-- else the current page (Daily Notes -> today's page). Needs umark.app installed;
-- Hookmark needs Accessibility permission (it already has it for its own hotkeys).
set umark to POSIX path of (path to home folder) & "Applications/umark.app/Contents/MacOS/umark"
return do shell script quoted form of umark & " roam"

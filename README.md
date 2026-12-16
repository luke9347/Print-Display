# Printer Display

Windows app for Bambu Lab printers: live cameras (P1/A1 picture stream and X1/H2/X2 RTSPS video),
status, a print queue read from `Print Queue.xlsx` with live statuses and learning ETAs, a last-layer
record for power cuts, and phone notifications through ntfy.

Download the latest build from **Releases → latest** (or the Actions tab), unzip, and run
`printer_display.exe`.

On first run it imports printers, the queue and the ntfy topic from the old Printer Display
(`%APPDATA%\Printer Display`). Its own files live in `%APPDATA%\Printer Display App`.

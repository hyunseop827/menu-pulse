# v1.8.2

- The numbers in the menu bar keep updating while an update message such as "You're up to date" is open; before, they stopped until it was closed.
- Menu Pulse opened inside the DMG no longer asks about **Open at login** and cannot turn it on there. The question appears the first time you open the copy in Applications.
- TEMP no longer loses a sensor for good: a sensor that was skipped after one impossible reading is read again within about an hour, also on Macs whose displays never sleep.
- The update component is now Sparkle 2.10.1. If Menu Pulse is kept in a folder whose name has Korean or other non-English characters, an update could in some cases be installed while Menu Pulse was still running, without reopening it; that is fixed for the updates that follow this one.

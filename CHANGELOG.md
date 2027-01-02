# Changelog

All notable changes to solstone will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- with computer sound on and screen turned off in solstone, settings didn't say that pausing computer sound for streaming websites, or for names you add under protected video, needs screen recording access. without it, computer sound doesn't pause for them and goes into your journal. that setting now says so and takes you to System Settings to allow it.
- if you pressed cancel when macOS asked whether to open the journal app, setup kept saying "opening your journal…" and never stopped. now it says it couldn't reach your journal, with a button to try again.

## [2.0.116] - 2027-01-01

### Changed

- settings no longer offers to discard browser pages that are waiting to go into your journal. once they're in your journal, you can delete them there. if some pages won't go in, settings offers to discard only those.
- in languages other than English, the new wording for discarding browser pages in settings shows in English for now.

### Fixed

- status and the menu bar could say "all caught up" while items your journal couldn't take were still on your mac, or while a source was waiting to finish setup again or downloading from cloud storage, or a paused photo import or a glow was still waiting to go in. now they show "connected" instead, with "nothing waiting to sync" in status when only items your journal couldn't take remain.
- status could say "all caught up" while photos from your library were still waiting on this device. it now says "connected" while they wait.
- if your journal couldn't take browser pages yet, status and the menu bar could say "all caught up" while pages were still waiting on your mac. those pages now count as waiting.
- a folder photo your journal couldn't take could still count as waiting. the app now sets that copy aside.
- the glow guide said and showed that your microphone was on even when microphone access was off. now it says and shows that a glow opens in typing mode, and VoiceOver no longer reads "microphone on" when access is off.
- when your journal's mark showed "this is your journal", VoiceOver read only the mark's colors and words. VoiceOver now reads "this is your journal" after them.

## [2.0.115] - 2027-01-01

### Changed

- apps you leave out under screen no longer stay out of computer sound, including apps already on your list. turn off computer sound under audio when you want it off.
- home no longer switches to status when something is waiting for your first journal, and you can create one from the menu bar. once your first journal connects, home shows how many memories are still to go in.
- when you connect to the journal on this mac, the solstone app now checks that it's yours and shows "this is your journal" under its mark, instead of asking you to confirm the mark. with a pasted link, it still asks you to.

### Fixed

- status and the menu bar could say "all caught up" while files, notes, photos or screenshots were still waiting on your mac, such as for a journal update. now they say you're connected. open a source's or folder's page to see what it's waiting for.
- if you started without a journal and created one later, you could be left on a settings page with setup unfinished. now the solstone app takes you through the last steps.

## [2.0.114] - 2026-12-31

### Changed

- computer sound now lives under audio alongside microphones and no longer needs screen recording or reopening the solstone app. if you have screen on and audio off, computer sound stops going into your journal until you turn audio on, which turns on your microphones too. if you already have audio on when you update, macos asks once for computer sound access. allow it and what your mac plays can go into your journal, calls and media included. leaving an app out under screen can now keep its sound out of computer sound too, including apps already on your list. we've checked this with Safari. web apps installed from Chrome, Edge or Brave share that browser's sound, so their sound can still go into your journal.
- when audio or screen doesn't have permission yet, turning it on from home now starts the macos permission step right away and opens that source's page with the permission button at the top.
- when the solstone app sends you to System Settings for privacy access, a small card appears by the System Settings window with what to do next and a button to return to or reopen the solstone app.

### Fixed

- on macos 27.2 and earlier, opening the solstone app for the first time could bring up a macos dialog asking to control your mac before you'd chosen anything. now macos asks only when you turn on something that needs it.
- when an update was ready and the solstone app happened to be checking for a newer one, your first click to restart and install could do nothing. now one click installs it.
- clicking a source in the status list did nothing. now it opens that source's page. thanks @dvanduzer.
- right after you connected a journal, status said "all caught up" and "everything is in your journal" before anything had gone in. now it says you're connected, with nothing waiting to sync.
- the browsers source looked turned on before you'd set a browser up. now it says "ready to set up" until a browser connects.
- without a journal, searching "add more" for email or AI chats showed "no matching sources". now it says those need a journal, and you can create or connect one from there.

## [2.0.113] - 2026-12-30

### Added

- the solstone app on your mac and the solstone extension in Safari now come in Vietnamese. the journal dashboard inside the app stays in English.
- the solstone app on your mac and the solstone extension in Safari now come in Marathi. the journal dashboard inside the app stays in English.

### Fixed

- if you paused at certain moments, such as the moment intake was starting, a few seconds of screen, sound or microphone from after the pause could still go into your journal. now none of that goes into your journal.
- when your mac was locked before intake had started, the solstone app kept starting microphone, screen and computer sound intake for a moment every few seconds, and those moments could go into your journal later. now it waits until you unlock.
- if you resumed right after pausing, the solstone app could stay paused. if you paused right after unlocking your mac and then resumed, the app could stay paused with no resume button. now it picks up again when you resume.
- when you moved on from a website you leave out in Chrome, Edge or Brave, and the window's title couldn't be read, the solstone app could take that browser back in too soon, so a moment of that website could go into your journal. now it waits a few seconds longer.
- just as a new segment started, every five minutes, a moment of an app or window you leave out could sometimes go into your journal. now the solstone app checks that it's kept out before screen intake starts, and waits when macos can't tell what's open.
- when protected video is on screen, the solstone app pauses and adds a short note to your journal with the video's title and times. a title that was on screen only while you had paused, or while your mac was locked or asleep, could end up in that note, and its times could cover that stretch too. now the note leaves out anything from those times.
- if you paused while the solstone app was scanning your photo library or syncing photos, details of your photos, and sometimes small copies of them, could keep going to your journal. now anything not already on its way waits until you resume, and a scan usually picks up where it stopped.
- if you connected the solstone app to a different journal, or turned photos off, small copies of photos waiting to sync could sometimes still go to a journal later, even the new one. now a waiting copy only goes to the journal that asked for it, and none go while photos is off. the waiting count can drop once after you update, then climb as your journal asks for those photos again.
- if an update failed just as the solstone app was about to quit, some sources on your mac could stop reaching your journal. active sources now resume. anything you paused stays paused.
- if you discarded waiting browser pages and the solstone app couldn't finish cleaning up, the discarded pages could come back and go into your journal in place of newer ones. now the newer pages go into your journal.
- if you discarded waiting browser pages while others were going into your journal, the solstone app could stop taking in browser pages, and none reached your journal, until you reopened it. now it skips the discarded ones and carries on.
- if the solstone app quit unexpectedly or was force-quit just as browser pages reached your journal, it could later stop taking in browser pages, even after you reopened it. now intake starts again when you open the updated app.
- if the solstone app quit unexpectedly or was force-quit, about the last 30 seconds of your screen could be lost. now it's usually only the last few seconds.
- if you paused sync just as the solstone app on your mac was getting a file ready for import, the file could still start syncing. it now waits until you resume sync.
- after the solstone app quit unexpectedly, it could say "all caught up" while part of what you shared hadn't reached your journal yet. now it just says "connected" while that part is unfinished.
- the address and key fields in settings couldn't connect your journal. we've removed them. you can still connect on this mac or paste a pairing link from another device.
- after you finished setting up your journal on this mac, settings could show your journal's mark and still say setup was in progress. that message now clears when the mark appears.
- while this mac was reconnecting to your journal, "open journal settings" could do nothing. it now opens settings.
- when settings showed "choice needs attention" or "saved connection unavailable", "technical details" could open a blank report. it now loads the report each time you open it.
- if your browser couldn't open for sign-in, the journal window could leave you waiting. it now reports the failure right away.
- if you start a new export while the first save dialog is still open, choosing a place in the older dialog could still start saving the older export alongside the new one. the solstone app on your mac now ignores your choice in the older dialog.
- when sync is paused or your mac isn't paired with a journal, the solstone app now includes newly saved desktop activity in the count of what's waiting to sync.
- the solstone app does less background work. it writes to disk less often while checking the folders and Obsidian vault you chose, and spaces out retries when your journal can't be reached.
- in Burmese, numbers, dates, times and file sizes in the solstone app could show Myanmar digits instead of the 0-9 digits used in the surrounding text. they now use 0-9 digits.
- in the solstone extension in Safari, in some languages the link for managing your sites could break onto a second line. it now stays on one line with its arrow.
- in Burmese, numbers in the popup and settings of the solstone extension in Safari could show Myanmar digits instead of the 0-9 digits used in the surrounding text. they now use 0-9 digits.
- in tile names and page titles, some letters in Vietnamese names, like the "Đ" in "Đặng", could show in a different typeface from the rest of the name. now the whole name matches.
- before you connect a journal, in some languages the "connect your journal" button in technical details and a source name in the "on this mac" list under "add more" could be cut off. both now show in full.
- the solstone logo at the top of the setup window was hard to read at night in light mode. now it's easy to read at any hour.

## [2.0.112] - 2026-12-29

### Changed

- your folders, including ones you've already turned on, now leave software packages (toolkits, code libraries and build output) out of your journal by default. the setup preview and each folder's page list what was left out, with a switch to bring them in. anything already in your journal stays there.

### Fixed

- when you copied an old file into a folder you'd already turned on, it could show up years back in your journal.
- in Hindi and Telugu, when something answered instead of your journal and didn't show a mark, the label under "what answered" could read awkwardly. it now reads naturally.
- in Telugu, the screen step in setup now shows the whole line about waiting for you to switch on solstone in System Settings. the end could be cut off.
- in languages other than English, when you bring in older screenshots, the progress count on the screenshots page now shows in your language.

## [2.0.111] - 2026-12-28

### Fixed

- with "choose photos with your journal" on for a folder, renaming an older photo could bring it into your journal even if you'd left older photos out. on your mac's own disk, a new photo with the old name could also get skipped.
- after you discarded waiting browser pages, the solstone app could still say pages had been waiting too long.
- when your mac couldn't reach your journal, web pages could start getting skipped after only a few hours of browsing. far more pages can now wait on your mac.
- in Safari, what the solstone extension had just taken in from a page could be missing from your journal if you closed the tab or went to another page.
- in the solstone extension in Safari, long site names now wrap in the note about what you're leaving out and in the question you see after an update.
- when you bring in older screenshots, the progress count no longer says skipped screenshots are in your journal.
- on macos 27.3 and later, the private browsing settings could describe steps that System Settings doesn't show. they now say to allow solstone for your browsers there.
- in German, Italian, Japanese, Korean, Simplified Chinese and Spanish, the solstone extension's steps for Safari now call its settings by the names Safari shows.

## [2.0.110] - 2026-12-26

### Added

- the solstone app on your mac and the solstone extension in Safari now come in Japanese and Korean. the journal dashboard inside the app stays in English.
- the solstone app on your mac and the solstone extension in Safari now come in Indonesian. the journal dashboard inside the app stays in English.

### Fixed

- when you add or remove a site in the solstone extension, long addresses now wrap in the confirmation so you can read the whole address without scrolling sideways.
- if your journal was offline or the solstone app had just started, a chat saved as a text file in a folder you've added could go into your journal as a note, or as a document if it was long. it could happen even with transcripts turned off, and even if you hadn't changed the chat. now each version follows your choice for transcripts.
- if the app couldn't save your choice when you turned off a folder, your screenshots or Obsidian, it could come back on the next time the app started. now the app tells you it couldn't save, and keeps trying while it's open.
- if you turned a folder off just as its older files were starting to come in, it could turn itself back on. now it stays off.
- if you paused a folder after choosing to bring in its older files, confirming turned the folder back on. now it stays paused, and the older files come in when you resume.
- in a folder you've added, if the solstone app found a file while your journal was offline, or when the app had just started, sometimes only its details went into your journal and what was in it never followed. now the file comes in whole once the app reaches your journal. if this already happened to a file, your next edit to it brings it in whole.
- with "choose photos with your journal" on for a folder, a photo could still go into your journal whole if the solstone app couldn't reach your journal when it started. now only its details go, unless your journal asks for the photo.
- if some of a folder's photos were only in iCloud, or part of the folder couldn't be reached, when you turned on "choose photos with your journal", those older photos could later come into your journal as if they were new. if you turn it on now, your journal doesn't choose from them until you scan older photos.
- if the app couldn't read its list of your folders when it started, it could start with an empty list, and you'd have to add your folders again. now your folders come back once the app can read the list. if the list is damaged, you still have to add them again.
- if the app couldn't open a screenshot in a folder you've added, sometimes only its details went into your journal. now the app tries it again later.
- when you choose "i already have a journal" on the welcome screen, the solstone app now looks for your journal on this mac. if it finds your journal running here, you can connect without pasting a link.
- if you allowed websites one at a time in Safari, an open page could still go into your journal after you turned the solstone extension off for that site. the extension now checks that Safari still allows the site first.
- when you let a site back in through the solstone extension in Safari, another site you'd left out in the solstone app on your mac could come back in too. it now stays out.
- if the solstone app ran out of room for pages while other pages were waiting to go into your journal, the extension in Safari could say browser pages were off. it now tells you when that space is full.
- in the solstone extension's popup in Safari, you can now remove local addresses such as localhost:5015. on a subdomain of a local site you left out, the popup now shows that it's left out too.
- after an update, the solstone extension could say it was on even when Safari no longer allowed any of the sites you'd added. it now shows that no new pages are going into your journal.
- if you turned screenshots off and later paired this mac with a journal, the app still looked through your screenshots folder. nothing went into your journal. now screenshots leaves that folder alone until you turn it back on.
- if the app couldn't read a screenshot, and one you took while paused later ended up under the same name, "try again" could put that one in your journal. now it stays out.
- if the app couldn't reach your journal right away when you chose "import once" for Claude Code or Codex, the last reply in a session could be missing. now the import waits until the app reaches your journal.
- after a lot of browsing, the solstone app could stop taking in pages from the solstone extension for good, and new pages after that didn't reach your journal. that no longer happens. if it had stopped on your mac, it starts taking in pages again when you open the updated app.
- if your mac lost power, or the app quit unexpectedly or was force-quit, while it was saving a page from your browser, the app could stop taking in pages from the solstone extension, even after you reopened it. it now recovers when it opens, and pages it had already taken in still go into your journal.
- when you undid an edit to a note in a folder you've added, put back an older copy, put back a note you had deleted, or edited a note around the time you renamed it, your journal could miss the change. it now gets the text that's in the file. if any of these already happened to a note, your next edit to it brings your journal up to date.
- in a folder you've added, if you edited a picture again before your last edit had gone into your journal, or cut a long note short, that file and others saved around the same time could get stuck waiting. now they go into your journal as usual.
- after you paired again, the waiting count could leave out files that were already waiting to sync. the count now includes them while you finish setting up the folder.

## [2.0.109] - 2026-12-26

### Added

- your journal can fill the screen, with a close button always in view. press ⌃⌘F to start and to go back to a window.
- new keyboard shortcuts: ⌘0 brings the solstone window to the front. with journal 2.0.122 or later, ⌘1 to ⌘9 open your journal's views in the order of its menu.

### Changed

- the title bar is gone from your journal window. the background runs to the top edge, and you move the window by the empty strip beside its buttons.
- you can make your journal window much narrower.
- your journal window no longer goes back a page or reloads from ⌘← or the right-click menu, so you don't lose what you were typing.
- with an up-to-date journal, you can close your journal window and come back to the same place, including what you were typing. the page stays until your mac needs the memory or you quit the app.

### Fixed

- security fix. another app on your mac could have taken the dashboard's local address while solstone reconnected, received requests meant for your journal, and used what they carried to reach your journal with the same access this mac has. your journal can't tell whether this happened. you can look in your journal's network and agents views for a device or agent you don't recognize, and unpair or disconnect it. that shows only devices and agents that were added, not what was read, changed or shared. the solstone app now keeps that address reserved.
- if your mac couldn't sync over the internet, the app sometimes said you had to pay for the free private network. it now asks you to update your journal.
- if the dashboard goes blank, the app tries to reopen it. you may lose what you were typing.
- with dashboard lock on, the first time you unlocked your journal window after opening the app, it could stay locked with another app in front. now the first unlock works.
- if the Window menu was how you first opened your journal after starting the app, the journal window stayed empty. now your journal opens in it.
- on macos 27, the about window now opens at a normal size. before, it could open several screens tall, with its links out of reach.
- on home, on the import and updates pages and in the screen recording steps, long labels and buttons now move to a new line instead of being cut off or running past the edge.
- file sizes now use your language's decimal mark, and month names keep their capital letter in German.
- on the import page, the app now uses the name Finder shows for a folder such as downloads or documents.
- in setup, a download's size is now shown whole. before, part of it could be cut, so 483.3 MB could read as 83.3 MB.

## [2.0.108] - 2026-12-24

### Changed

- in settings, the agent instructions you can copy now call the app the solstone app for mac.

## [2.0.107] - 2026-12-24

### Added

- the solstone app on your mac and its Safari extension now come in Brazilian Portuguese. the journal dashboard inside the app stays in English.

### Changed

- in Spanish, French, German and Italian, wording across the solstone app on your mac is corrected and reads more naturally. a few lines in Simplified Chinese are corrected too, mostly on the import page.

### Fixed

- on macos 27.3 and later, the solstone app on your mac now calls the list it needs in System Settings by its new name (System & App Protection Override) and says what to click there.
- on macos 27.3 and later, you can now choose which of the browsers solstone checks to allow. leaving out websites works in the ones you allow, and private windows too in the ones set to English. in the ones you don't allow, websites you've left out and private windows can still reach your journal, and settings names those browsers.
- in the solstone app on your mac, lines that count things now read right when there is only one, such as "1 of 1 note in your journal". in languages other than English, that includes how many folders are on and how long a pause has left.
- in languages other than English, the note that a folder overlaps with another folder, your Obsidian vault or your screenshots folder now reads right.

## [2.0.106] - 2026-12-22

### Fixed

- when sources are turned off or no journal is connected, the solstone app on your mac now wakes up and reads or writes to disk less often.
- the solstone app on your mac now does less background work when scanning folders you've added or your Obsidian vault, in settings and the journal window, and while your screen is locked.
- if your mac hasn't reached your journal for a long time, the solstone app now reconnects on its own once it can reach your journal on your home network or VPN again. before, on some setups it could forget your journal and ask you to pair again.

## [2.0.105] - 2026-12-21

### Changed

- the updates settings screen now explains that update checks fetch signed update files from updates.solstone.app and leave ordinary server logs, like visiting any website.
- the solstone app icon is now a flat sun on a plain cream background. on macos 26 and later it also has a dark version and follows your clear and tinted icon settings.
- where the solstone app said "network app", it now says "network view".
- if the page your browser shows after a sign-in from your journal can't use what came back, it now says so and tells you where to check.

### Fixed

- if you switch from one Obsidian vault to another before the first one has finished setting up, the first vault's notes now stay on your mac. before, they could go into your journal with the second vault's.
- if the solstone app can't read its saved list of folders, it now keeps that file beside the new list instead of writing over it.
- choosing "remove from home" in a tile's own window now tells you if the tile couldn't be removed.
- turning Obsidian on or off now tells you if the change couldn't be saved.

## [2.0.104] - 2026-12-21

### Changed

- before you connect a journal, wide home windows now open to options to create or connect your journal until memories are waiting, and turned-off sources show what each source takes in for your journal instead of "turn it on any time."
- screenshots now lives under "add more" before you connect a journal, and the app no longer shows orange warning badges if you've never connected one.

### Fixed

- the "your journal" settings view no longer shows a re-link warning or dashboard lock before a journal is connected.
- before a journal is connected, disabled folder controls no longer appear on the screenshots screen and "0 MB" no longer appears under "your journal".
- "pause" no longer shows in the menu bar when no source is running and no journal is connected, and the "show me where" preview now adapts to dark mode.
- status now reads "can't check what's waiting on this device right now" instead of "all caught up" when waiting counts can't be read.
- failing to save a setting change on home, remove a tile from home, or switch a folder now shows an error instead of failing silently.
- pairing with a journal on this mac no longer shows an unavailable mark before your journal's mark is confirmed.
- importing Google Takeout photos now asks you to connect your journal or confirm its mark when that's what is missing, instead of saying scanning isn't available.

## [2.0.103] - 2026-12-20

### Changed

- you can now start using the solstone app on your mac before you connect a journal. choose what to share, then see how many memories are waiting on this mac.

## [2.0.102] - 2026-12-19

### Changed

- with the Claude Code or Codex source on, the solstone app on your mac now also takes in each session's last reply, once the session has been quiet for 30 minutes. before, a reply went into your journal only with the next thing you typed, so the answer that ended a session was left out. tool output and non-interactive or SDK sessions stay out. last replies need an updated journal, and once yours is, sessions still in Claude Code's or Codex's own logs get theirs too. thanks @dvanduzer.
- the "how glow works" guide now shows four small scenes: open a glow, type instead, return to voice, finish. each has a line on how to do it, and the one you point at plays. you see the guide the first time you open a glow, and again from glow settings.

### Fixed

- when a deleted Obsidian note is missing on two checks in a row before a five-minute segment closes, the solstone app on your mac now drops all waiting changes for it from any still-open segment (before, changes waiting in an earlier open one could still go into your journal). a note not yet in a closed segment stays out of your journal; for one already in a closed segment, only a removal notice for its last included name and folder goes into your journal instead, and earlier memories stay. segments already closed and waiting to sync are unchanged.
- a tile that is open when you remove or update it now closes the next time the app checks on it, instead of staying open until it next reads your journal.
- pairing the solstone app on your mac with your journal no longer waits for you to answer macos's local network prompt. the app now names your mac from the name you gave it in System Settings, so your journal's paired devices may show your mac under that name the next time you pair.

## [2.0.101] - 2026-12-18

### Added

- once your journal is updated, pairing with it asks you to compare the mark the app shows with the one in your journal's network app, and nothing goes into your journal until you confirm. existing pairings keep working.

### Changed

- pairing the solstone app with your journal on this mac, from setup or settings, now asks for that comparison once your journal is updated.

### Fixed

- in a glow, your speech could reach your journal in separate pieces. longer glows now reach your journal in five-minute segments, and within each segment your speech stays together until the microphone goes off or you start typing.
- the audio total in the status pane and on the audio page of the solstone app on your mac previously stayed at "nothing yet" even while audio went into your journal. new audio the app takes in for your journal is now counted, excluding what the "silence music in computer sound" setting silences. audio from before this update isn't added to the total.

## [2.0.100] - 2026-12-16

### Added

- you can now turn off photos from the photos page in the solstone app on your mac, even while it is still scanning your library. it asks you to confirm first. turning it off stops photos for your journal and removes the scanned library details. photos already in your journal stay, and nothing changes in your photo library.

## [2.0.99] - 2026-12-15

### Added

- when Claude Code or Codex session logs are in their usual places on your mac, the solstone app for mac now offers each as its own source under "add more". you can import your existing history once, or keep the source on for both existing and new sessions. this works once your journal is updated. only what you typed and the reply before it go into your journal (Claude Code prompts older than its kept transcripts arrive without replies), while tool output stays out.

### Changed

- the terminal source now appears only when tmux is running on your mac or terminal is already turned on.

### Fixed

- the solstone app on your mac uses less CPU and wakes up less often while paused, idle, or showing settings or the journal window.
- the solstone app on your mac uses less CPU and memory during screen intake, when websites are left out, and during imports.
- the solstone app on your mac finishes audio segments faster.
- when photos is turned off, the solstone app on your mac stops repeated background checks with your journal.

## [2.0.98] - 2026-12-15

### Fixed

- the solstone app on your mac does less steady background disk work while running.
- the status indicator in the window, the status pane, and the menu bar now agree on what's syncing and what's waiting across all sources on your mac. the count covers only finished items queued for your journal, status shows "syncing" only while items are moving and "waiting" between transfers, and a screen session that also carries audio or activity is listed once under screen.
- items your journal declined or couldn't accept no longer hold the status indicator out of "connected", show a notice on status that a glow couldn't be added, or show a delivery error notice on browsers. you can still see and remove screen and audio segments your journal couldn't take all of under technical details.


## [2.0.97] - 2026-12-14

### Added

- once your journal is updated, choose "open glow" from the solstone menu bar icon to speak or type a thought into your journal.

### Fixed

- recent imports now show when a file reached your journal and only mark it complete or failed once your journal confirms the outcome, instead of marking every file as already in your journal.
- the screenshots row in import no longer says screenshots come in on their own before you set them up.
- sources no longer say "needs attention" during initial setup, startup, quit, brief retries, or routine waiting (including notes not on this mac yet, skipped Obsidian notes, and an interrupted first photo scan). if audio or screen cannot restart on its own, only the affected source asks for attention with a plain message instead of a system error.
- browsers, Obsidian, activity, and private windows now offer direct buttons to fix issues (opening settings, choosing a folder, or trying again), including activity and private-window issues while screen is off. an Obsidian vault already in your journal now shows as "setting up" until you confirm it.
- screenshots now notices when your screenshots folder goes missing or cannot be read and lets you choose a folder or try again. screenshots stays off when you turn it off, even if folder access changed, and keeps using the folder you chose when macos changes its default screenshot location.
- terminal now asks for attention with a "try again" button if terminal intake stops repeatedly, adds a button to move solstone for tmux in, and no longer stays stuck on an old send error after waiting items are removed.
- import now lets you reload the import list in place if it could not be read, and adds a "check for updates…" button when waiting on a journal update. Google Takeout photos issues now show in the menu bar and status too.

## [2.0.96] - 2026-12-13

### Added

- in import, you can check Downloads or another local folder for exports your journal supports. the app reads file lists inside ZIP files on this computer. you can check once or turn on repeat checks. you choose what to send.
- you can now bring Google Takeout photos into your journal from import in the solstone app on your mac, once your journal is updated. the solstone app scans ZIP or TGZ parts or an unpacked export in place without copying the whole archive, and only small copies of the memorable photos your journal chooses come in. your export stays where it is as your main copy.

### Fixed

- the solstone app for mac now recognizes Whisper transcripts with extra spaces around the header row in a .tsv file.

## [2.0.95] - 2026-12-10

### Fixed

- on your mac, when a lot has changed in your Photos library since the solstone app last checked, it now catches up in steps instead of checking your whole library again.
- on your mac, photos no longer says it needs attention when a check fails only because the connection to your journal dropped, the check was interrupted, or your journal was busy. the solstone app tries again on its own.
- on your mac, if the solstone app goes so long without reaching your journal that its private network access runs out, it now reconnects on its own once your mac is back on your home network or your VPN. before, it kept retrying and did not reconnect on its own.

## [2.0.94] - 2026-12-09

### Changed

- the screens for bringing photos from your Photos library or from folders on your mac into your journal, and the request to use your Photos library, now follow your mac's language in the languages the app already follows. they were in English before.

### Fixed

- on a mac that has never had the solstone app, a freshly downloaded copy now opens. from 2.0.61 through 2.0.93, your mac would not open it, saying Apple could not verify it was free of malware. updating from inside the app was not affected.

## [2.0.93] - 2026-12-09

### Added

- you can now bring photos from your Photos library into your journal with the solstone app on your mac, once your journal is on 2.0.105 or later. it reads the details of your photos and takes in small copies of only the photos your journal picks. nothing in your library is changed, and hidden photos are never read.

### Fixed

- opening a link from your browser to return to the solstone app on your mac now brings up the app or your journal (keeping your current page if its window is already open) instead of showing a pairing error in settings.
- the journal window on your mac now keeps your open page during brief connection drops without locking again when dashboard lock is on. opening your journal from the solstone app while it's already open also stays on your current page instead of going back to today. if a page has to reload unexpectedly, export status updates keep coming through.

## [2.0.91] - 2026-12-08

### Added

- the solstone app on your mac and its Safari extension now follow your mac's language across nine additional languages: Latin American Spanish, German, Italian, French, Thai, Hindi, Telugu, Burmese, and Simplified Chinese. the journal dashboard inside the app stays in English for now. for Burmese, the extension's description in Safari stays in English while its popup and settings show Burmese. anything not yet translated stays in English.

## [2.0.90] - 2026-12-06

### Changed

- starting with this version, the solstone app also checks a post-quantum signature (ML-DSA-65), alongside the existing update signature, before it installs an update. when the solstone app installs the journal app for you, it checks the journal app the same way before opening it.

### Fixed

- settings no longer labels a paired journal on another device as "this mac" when an older saved local address is still on disk.

## [2.0.89] - 2026-12-05

### Changed

- the journal window now keeps dismissed notices and active journal PIN unlocks (until they time out) when you close it, reconnect, or restart the app, unless the window has to use a new local address. they clear when you disconnect this mac, switch journals, or pair again.
- when your paired journal is on this mac, opening it from the solstone app, including at the end of setup, now opens it inside the app's journal window instead of your browser. older setups that use a saved address on this mac without pairing still open in your browser.

### Fixed

- opening the journal window directly now shows your journal's confirmed mark in the title without opening settings first.
- after you sign in to an outside service from your journal, or cancel, the browser tab now directs you back to your journal to see the result. it used to say you had signed in even when you cancelled.
- the solstone app on your mac no longer adds existing notes to the "so far" count for Obsidian when you switch vaults or pick one after cancelling a duplicate-vault warning. when you turn a vault on, existing notes not on this mac yet or in an unreadable folder also stay uncounted.

## [2.0.88] - 2026-12-05

### Added

- "add more" now opens a searchable pane for turning on sources on this mac and picking files to import. once your journal is updated too, it also lists journal syncs, guided importers, and sources available on your other devices; choosing a journal sync or guided importer opens that page directly in your journal.
- when an Obsidian vault is already on this mac and Obsidian isn't set up yet here or on another paired device, home shows a dismissible card to turn it on.

### Changed

- home now keeps audio, screen, import, and "add more" in view alongside active sources. background sources that are off live inside "add more" until turned on. when several background sources are running, those that don't need attention tuck into a collapsible section, while any source needing attention stays visible on home.
- once your journal is updated too, imports from another device or a browser that are waiting in your journal for your review now appear in import alongside items from this mac, without counting any item twice.

## [2.0.87] - 2026-12-04

### Fixed

- with dashboard lock on, coming back to the journal window no longer flashes your journal's own lock screen before the dashboard appears.
- if this mac has no login password, the note in dashboard lock settings now says your journal PIN still locks the dashboard, if you set one.

## [2.0.86] - 2026-12-03

### Added

- you can now turn on dashboard lock in the solstone app's settings, and the journal window on this mac then asks for Touch ID, your apple watch, or your mac password. pages you open in a browser still use your journal PIN if you set one.

- once your journal is updated too, you can import an Apple Journal export folder or `.zip` through the solstone app on your mac. the app converts embedded HEIC photos to JPEG while keeping their date and orientation, leaves out videos and Apple's placeholder icons, and includes your entries and voice recordings before the export goes into your journal.

### Changed

- in folders you've added to the solstone app, HEIC, HEIF, TIFF, GIF and BMP photos now convert to JPEG (keeping their date and orientation) before going into your journal, while screenshots in those formats still convert to PNG.

## [2.0.85] - 2026-12-02

### Added

- once your journal is updated too, you can bring notes and inline images from Apple Notes on your mac into your journal, from the solstone app's import page. the first import asks for access to Notes and doesn't need Full Disk Access. running it again brings in only new and changed notes. every import skips Recently Deleted folders and locked notes, and leaves out PDFs, checkmarks and audio transcripts.

### Fixed

- when this app checks for updates, it no longer sends its installed app version to the update server.

## [2.0.84] - 2026-12-01

### Fixed

- when a pairing link lists several addresses and your journal doesn't answer on any of them, pairing now gives up much sooner, instead of waiting on each address in turn, and the message names the addresses it tried.
- when local network access is off for the solstone app, pairing now says so and where to switch it on. before, it said it couldn't reach your journal.

## [2.0.83] - 2026-11-30

### Added

- for folders in iCloud Drive and other cloud storage apps, the solstone app can now download cloud-only files so they can go into your journal, off by default per folder. turning it on first shows roughly how much will download and asks you to confirm. downloads wait during sleep, low power mode, or on a metered or low-data connection. for iCloud Drive, once your journal has them, the solstone app removes from this mac the copies it downloaded. your files stay in iCloud.

### Fixed

- folders now skip macos packages like Pages, Keynote, Numbers and RTFD documents. before, the files inside them went into your journal one by one.
- files you rename while they're only in cloud storage no longer show up in your journal as removed.
- while a folder's files are going into your journal, its progress now updates as each batch arrives.
- in the solstone app's journal window, saving or downloading a file from your journal (like service logs or an email attachment) now opens a save dialog. before, nothing opened.
- pairing with a link now works when this mac reaches your journal through a VPN. before, the link failed right away.
- when your journal's pairing window has closed, the solstone app now tells you to get a fresh link. before, it said it couldn't reach your journal.

## [2.0.82] - 2026-11-29

### Fixed

- when your journal is too old for folders, choosing a facet for a folder now asks you to update your journal first, instead of repeating the folder's "waiting for a journal update" status.

## [2.0.81] - 2026-11-28

### Added

- you can now add folders on this mac as a source in the solstone app, once your journal is updated too. choose which kinds of files come in (notes, documents, transcripts, screenshots, photos, or other files as names and details only), pick an optional facet, and preview what will come in before anything goes into your journal. when you add a folder, you choose how far back older files come in. changes go into your journal in five-minute segments. files stored only in iCloud stay in iCloud until you open them on this mac. pausing a folder holds new changes on this mac until you resume. changes waiting on this mac go into the journal you connect.

## [2.0.80] - 2026-11-27

### Added

- a website you leave out now stays out of your journal in Firefox and Firefox Beta too, from version 162. while it shows in a Firefox window, Firefox stays out of what the solstone app takes in from your screen, and the website's title and address stay out of activity. with browser addresses on, the addresses of the other pages Firefox shows now go into activity, as they do in Safari, Chrome, Edge and Brave. to check, the solstone app turns on Firefox's own accessibility support, which uses a little more memory and stays on until you quit Firefox. older versions of Firefox aren't checked.
- once your journal is updated too, exporting a copy from your journal in the solstone app saves straight to the folder you pick on your mac, checks the saved file, and lets you resume where it left off after a connection drop or sleep.

### Fixed

- terminal now marks every tmux session you've listed in `output_sessions`, even while you're using it, so an updated journal can usually tell the agent's work there from yours. thanks @dvanduzer.

## [2.0.79] - 2026-11-26

### Added

- once your journal is updated too, large imports in the solstone app go into your journal in pieces and pick up where they left off after a connection drop, sleep or app restart. the import tile and page show live progress.

### Changed

- clicking a journal link in Safari or the Claude app's Chat tab now opens it straight in the solstone app on your mac, without stopping at the web page or a browser prompt. Chrome and Edge still open the web page, with an open-in-app control in the address bar, and Firefox stays on the web page.

### Fixed

- if the solstone app cannot read a waiting screenshot on your mac for a moment, that screenshot now stays waiting and the app tries again later. before, the app could treat it as if you had deleted it, so it never went into your journal.
- clicking "Stop Sharing" in macos now marks screen as "needs attention" in the solstone app with a "try again" button, and audio stays on when you also have it on. before, both screen and audio stayed on "setting up".

## [2.0.78] - 2026-11-25

### Fixed

- VoiceOver no longer says "off" twice when reading the solstone app's menu bar icon while every source is off.
- after a brief connection drop, the solstone app now tries a waiting import again within seconds instead of waiting 15 minutes.
- while an import is on its way to your journal, the solstone app now keeps your mac from going to sleep on its own, pauses if you put it to sleep, and picks up again on wake.

## [2.0.77] - 2026-11-23

### Fixed

- when an audio or screen segment ends with no audio or frames in it, the solstone app no longer leaves an empty file for it, so none goes into your journal.
- VoiceOver no longer repeats the status word when reading the solstone app's menu bar icon.

## [2.0.76] - 2026-11-23

### Changed

- when your journal needs you to look over an import before it starts, such as an Apple Health export, the solstone app's import page now keeps it under "waiting for your review", with a button that opens it in your journal. before, it showed as needing attention, and "try now" sent it again.
- the import tile on the solstone app's home now shows when an import is waiting, sending, ready to review or needs attention.
- the import page now lists your latest imports under "recent". each one opens in your journal.

## [2.0.75] - 2026-11-22

### Fixed

- opening a pairing link while the solstone app is already paired with your journal no longer leaves the app window blank or opens an empty window. opening a journal link no longer opens an extra empty window.

## [2.0.74] - 2026-11-21

### Added

- the Obsidian page in the solstone app now shows which other devices share notes with your journal, once your journal is updated too. you can still choose a vault on this mac.
- in the solstone app's journal window, your journal's import page can now open this mac's file picker. before, nothing opened.
- the "more imports" link on the solstone app's import page opens your journal's import page in the journal window.

### Changed

- the solstone app's import page takes any file now, and your journal decides what it can bring in.

## [2.0.73] - 2026-11-19

### Fixed

- if the solstone app closes just after taking in a stretch that holds only activity, that activity now reaches your journal the next time the app opens. before, it stayed on this mac. thanks @dvanduzer.
- a tmux session named in `output_sessions`, such as one an agent works in, is no longer taken in again each time it writes something that leaves the screen as it was. before, a session left as it was overnight could come back in your journal as the same new memory, over and over. thanks @dvanduzer.
- the solstone app now finds your journal on this mac when the folder name contains a backslash or double quote.

## [2.0.72] - 2026-11-17

### Fixed

- the solstone app no longer downloads screenshots from iCloud just to check your screenshots folder.

## [2.0.71] - 2026-11-16

### Fixed

- the menu bar icon now shows its orange dot when something needs you. before, the dot wasn't drawn.
- when the dot is about an update, the menu bar menu now says so: "update ready · installs when you quit and reopen" once it's downloaded, or "update available" before that. with nothing to report, it has "check for updates…". before, the menu never mentioned updates.
- while the window is too narrow to show the sidebar, the sidebar button shows a dot when something in it needs you.

## [2.0.70] - 2026-11-15

### Fixed

- when your journal asks you to confirm something in the solstone app's journal window, like unpairing a device or redoing a day from scratch, the solstone app now shows you the question. before, it answered every one as if you'd pressed cancel, so nothing happened.

## [2.0.69] - 2026-11-14

### Added

- when paired with your journal, the solstone app now opens journal links in its journal window.
- a website you leave out now stays out of your journal in Chrome, Edge and Brave too. while it shows in one of their windows, that browser stays out of what the solstone app takes in from your screen, and the website's title and address stay out of activity. Firefox isn't checked.

### Changed

- on macos 27, settings now calls Accessibility by the name macos gives it there, Device Control and Data Access, everywhere it comes up.

### Fixed

- the solstone extension in Brave now reaches the solstone app, so it uses the app's list of websites you leave out, as it does in Chrome and Edge. before, it kept its own list.
- the solstone app writes to this mac's disk much less while nothing is changing. before, it saved the same empty screenshots file again and again, even with screenshots never turned on.
- with websites left out, the solstone app no longer keeps checking your browser windows while this mac is locked or asleep, which kept this mac busy for nothing.
- while this mac is locked and nothing is going to your journal, the solstone app checks that it can still reach your journal about twice a minute. before, it checked every two seconds around the clock, which kept this mac and your journal busier than they needed to be.

## [2.0.68] - 2026-11-14

### Changed

- leaving a website out now needs Accessibility (called Device Control and Data Access on macos 27), because without it solstone can't tell which website a window shows. until it's allowed, websites on your list aren't kept out of your journal, and Safari and Picture in Picture are no longer left out of your journal in their place.

## [2.0.67] - 2026-11-13

### Fixed

- when imports still on this device aren't going to your journal, the import page now says just that. before, it said they wouldn't go on their own, but an import your journal turned away goes again on its own once your journal is updated.

## [2.0.66] - 2026-11-12

### Fixed

- when you pair this mac with a new journal, or with the same journal again after you disconnect it, your Obsidian notes go into it, and screenshots asks again how far back to start, as when you first turned each one on. before, only notes you changed after pairing reached that journal.

## [2.0.65] - 2026-11-11

### Added

- import, a new tile beside your sources, adds PDFs, audio, images and text to your journal. choose files on its page, or drop them anywhere on the solstone window. each one waits on this mac until your journal has it, and status counts the ones still waiting. a HEIC photo goes in as a JPEG.
- screenshots is a new source. turn it on from its tile, choose how far back to start, and the solstone app takes in the screenshots you take on this mac. your journal keeps each one at the minute you took it, other files in the folder your screenshots save to stay where they are, and a HEIC screenshot goes in as a PNG.
- when an update has waited a few days for you to quit and reopen solstone, the app now asks whether to restart and install it. it restarts only when you choose to.

### Changed

- the solstone window now opens on your sources. each one has a tile with its state and a switch. beside them, status shows how much each source has taken in so far, and clicking a tile shows that source's page there instead. the sidebar is now home, your journal, this mac, updates and help, and every source setting you had is still there, on that source's page.
- the menu bar icon's menu is now shorter. it names a source only when that source needs attention, and each source's state is on its tile in the window.
- a narrow solstone window now keeps its sidebar behind a button, and at its narrowest shows one column at a time.
- a segment your journal didn't take all of is now listed in status, under your journal, where you can remove it. solstone still tries it again later, and status doesn't count it as waiting.
- the app now says computer sound everywhere it used to say system audio.

### Fixed

- while an update waited for you to quit and reopen solstone, the app stopped checking for newer ones, so a solstone app that stayed open could stay on an old version long after a newer one came out. it now keeps checking on its usual schedule, and a newer release takes the waiting one's place.
- with no journal paired, the menu bar icon no longer looks paused while your sources are on.
- status no longer says "all caught up", or "all good", while segments are still on this mac waiting to reach your journal, such as when solstone was waiting a while before trying again. it now counts them.
- a note that a microphone isn't coming through now shows only on audio's page, and a note about computer sound only on screen's page, instead of on both.
- a recent update left a small folder, with nothing you shared in it, on your mac for each segment your journal already had. it's now removed once your journal has the segment, and the ones already left behind are removed on their own. thanks @dvanduzer.
- the ☼ that terminal shows in tmux's status bar no longer brings another `_` with it each time terminal resumes or the app opens, which pushed session names out of view. the next start clears the ones already there. tmux session and window names with accented letters or symbols now also come into your journal as they are, instead of with `_` in their place. thanks @dvanduzer.
- if solstone for tmux moved into terminal, terminal now keeps finding tmux after Homebrew upgrades it. thanks @dvanduzer.
- the menu no longer shows "terminal history: continued" after solstone for tmux has moved in. thanks @dvanduzer.
- terminal now reads `terminal-settings.json` in `~/Library/Application Support/Solstone/` every time it starts, so you can choose tmux sessions that go into your journal whenever their output changes, such as ones where an agent works on its own, even if solstone for tmux had no settings when it moved in. for example, `{"output_sessions": ["agent-*"]}`, then turn terminal off and on again. a setting terminal can't use stays at its default. thanks @dvanduzer.

## [2.0.64] - 2026-11-09

### Added

- when Safari allows the solstone extension on every website, the extension's settings now have a field to leave a site out by typing its address, so it stays out before you ever open it. they also say that Safari's own settings don't show the sites you leave out. thanks @dvanduzer.

### Fixed

- when terminal is the only source running, the menu and status now say so. opening settings starts on status.
- a terminal segment from eight or more tmux sessions now goes into your journal instead of waiting on your mac, once your journal is updated too.
- settings now calls its website list "websites you leave out", and its button says "leave out", so it's clearer that a site you type there stays out from the first time you open it. thanks @dvanduzer.
- settings now says that a left-out website keeps Safari out of screen intake even when the page is in a window behind other windows, and that switching onto a left-out page pauses screen intake for a few seconds.
- starting the solstone app a second time from a terminal no longer leaves the solstone extension in Safari unable to reach the app until you quit and reopen it. a second copy now leaves the open app alone and exits, and an unknown word, like `status`, now prints how to open the app instead of starting it. thanks @dvanduzer.
- a segment the app couldn't move aside on your mac is no longer retried at every start, and leftover folders with nothing you shared left in them are now removed on their own. any that still hold something you shared stay where they are. thanks @dvanduzer.
- when a segment's audio had a gap, the app kept a second copy of that audio in a leftover folder on your mac, even after your journal held it. it no longer does. thanks @dvanduzer.

## [2.0.63] - 2026-11-08

### Added

- terminal is now a source. turn it on in settings › sources and the app takes in your tmux sessions, and all of it goes into your journal. it needs tmux on this mac, and it works in any terminal session, including when you SSH into this mac. pausing or quitting the app stops it.
- if solstone for tmux is on this mac, turning terminal on asks first, then moves it in. what it still has waiting goes into your journal through this app, anything that can't go stays on this mac, and solstone for tmux stops for good.
- Obsidian is now a source. turn it on in settings › sources, pick a vault or choose a folder, and every note in that vault goes into your journal, then each one as it changes. your vault stays as it is.

### Changed

- once macOS allows solstone to use Accessibility (called Device Control and Data Access on macOS 27), activity uses it for browser addresses, and for window titles when screen recording is unavailable. they go into your journal, with no separate step. if macOS already allows it and you haven't turned it off, this starts with this update. solstone doesn't ask for it during setup, and you can turn it off under activity in settings › sources.
- the solstone extension in Safari now takes in the websites Safari allows it on, except the ones you leave out, and all of it goes into your journal. if you added websites in the extension before this update, only those go in until you choose otherwise.

## [2.0.62] - 2026-11-07

### Changed

- settings › help now says "need a hand? reach us." an AI agent reads your request and drafts our answer, and a person at sol pbc may read it too.

## [2.0.61] - 2026-11-06

### Changed

- with Accessibility on in macos (Device Control and Data Access on macos 27), a website you leave out now keeps only Safari out of screen intake while it shows. the rest of your screen keeps going into your journal, as it already did without Accessibility.
- "allow accessibility for activity" in settings › sources now says that checking Safari for the websites you leave out uses the same access, whether the toggle is on or off. if macos has the permission off, the toggle shows it's off and links to System Settings.
- the "your · journal" mark is now easy to see on any background.

### Fixed

- after you switched away from a website you leave out, its title could go into activity beside the next page's address. a title and an address now go in together only once they've settled.
- "browser addresses are unavailable" no longer shows in settings when the app in front isn't a browser.
- when the solstone app opens its settings window as it starts, it now shows in the Dock and when you press command-tab. before, it could stay missing until you reopened settings from the menu bar.

## [2.0.60] - 2026-11-06

### Fixed

- on some setups, the solstone app couldn't reach your journal on this mac, even while it was running. this resolves it.

## [2.0.59] - 2026-11-05

### Fixed

- in Safari, the solstone extension's toolbar icon, popup and settings no longer say "on" before the solstone app has answered, and no longer flash "can't reach the solstone app" while the extension restarts in the background.

## [2.0.57] - 2026-11-05

### Added

- when something other than your journal answers, the app now tells you and shows both marks to compare.

### Changed

- with a website left out and no Accessibility access (Device Control and Data Access on macos 27), only Safari stays out of screen intake now. before, your whole screen stopped going into your journal whenever a Safari window was open, even behind other apps.
- while any website is left out, Picture in Picture from Safari, and from other apps that use macos's own player, stays out of screen intake.
- in Safari, when the solstone extension takes in a page, a link inside a sentence now stays in that sentence, and the site that link points to no longer goes into your journal. before, the sentence had a gap.
- adding a website no longer brings up macos's Accessibility prompt. settings says what it's for, and asks only when you press "open System Settings".
- the menu now says when Safari is out of screen intake, and when screen intake is paused for websites you left out.
- in Safari, the solstone extension's button that takes a site off your left-out list now says "stop leaving out". before, it said "include", which read like adding the site to your shared sites.

### Fixed

- on a shared mac, the solstone app now checks that a journal on this mac is yours before it connects to it, opens it or shows its mark. if it's someone else's journal, the app says so and leaves it alone. before, it took whichever journal answered on this mac for yours.
- with a website left out and no Accessibility access, Safari's window titles no longer go into activity. before, they did, so a website you left out could reach your journal through its title.
- when an update links this mac to your journal on its own, the menu now says "confirm your journal's mark", instead of the app answering for you. what you've shared waits on this mac until you answer, then goes into your journal.
- the menu bar icon, the menu and settings now agree on whether you're connected, and say connected only once the app has reached your journal in the last few seconds. while the app reconnects, the status stays on connecting, and says offline after about 30 seconds without reaching your journal.
- in Safari, some pages the solstone extension takes in, like ones on news and documentation sites, could reach your journal with almost none of their text. their text now goes into your journal.
- answering "that doesn't match" while switching journals now keeps your current pairing.
- from this version on, when you choose "continue anyway" because your journal's mark couldn't be checked, settings no longer says "this is your journal".

## [2.0.55] - 2026-11-03

### Fixed

- this is a security fix, please update. someone who got you to use a pairing link they made could pair this mac with their journal while it showed your journal's mark. what you share with the solstone app on this mac then goes to their journal. this mac now works out the mark itself, so a link someone else made shows their journal's mark, not yours. if you paired before this update, compare the mark this mac shows with the one in your journal's network app, opened on the computer your journal lives on, not from the solstone app. if they don't match, disconnect this mac from that journal and pair again with a link from your journal.
- your journal's mark now has the same colors and layout on this mac as in your journal's network app: darker words, its own colors around each icon. when your journal's mark can't be worked out, it shows as unavailable.
- pressing return no longer answers the mark question.
- connecting from settings to your journal on this mac checks it for you and no longer asks you to compare marks. pairing with a journal on another computer, or from a pasted link, still asks.
- VoiceOver now reads your journal's mark, its colors and then its words, next to "does this match your journal?" and in settings. before, it read nothing there.

## [2.0.54] - 2026-11-01

### Added

- in Safari, the solstone extension now also takes in whether the tab was in front, whether its window had focus, whether audio or video was playing, the page's language, which browser it is and its version, and how long the tab has been open with the extension running, and all of it goes into your journal.
- in Safari, choose whether the solstone extension pauses when you pause the solstone app. the setting is on by default; turn it off in the extension's settings and it keeps taking in the websites you share while you've paused the solstone app, and all of it goes into your journal.
- the solstone extension now uses the list of websites you leave out in settings, in Safari and, from extension 0.5.0, in other browsers. a website you leave out in the extension, including one you'd already left out, shows up in that list. one you include again comes off it. with an older extension, leave a website out in the extension as well.
- in sources, each browser shows how long ago the last page you shared from it was.

### Changed

- in Safari, adding a website in the solstone extension now shares all its sites and pages, like www.example.com and mail.example.com, and the confirmation says so before anything is shared. a website you added before this update still covers only its exact address, and the extension's settings say to remove it and add it again to include the rest.
- in Safari, once you've agreed to share, a website you allow the solstone extension on in Safari is added to "sites you add", and the extension tells you. one you allowed before this update is offered first, so you can choose "don't add". removing a website or leaving it out stays that way.
- in Safari, in "all sites", leaving out bank.com now leaves out all bank.com sites and pages, like www.bank.com and login.bank.com, including websites you left out before this update.
- in Safari, when a website you added sits under another website you added, like mail.example.com under example.com, removing the wider one keeps the one under it going into your journal. if Safari already allows a website under one you add, the extension says why Safari didn't ask and how to allow it in Safari's settings.

### Fixed

- in Safari, after the solstone app updates, a tab you already had open on a website you share could stop being taken in while the solstone extension still showed the website as "on now". the extension now shows "reload this tab to begin" for that website until you reload the tab.

## [2.0.53] - 2026-10-31

### Fixed

- if solstone's check of a Safari window's address was cut short, that window's title could still go into activity, even when it showed a website you left out. a check that's cut short now keeps the title and address out.

## [2.0.52] - 2026-10-31

### Added

- in settings, you can now leave out websites: while one shows in Safari, screen intake pauses and it stays out of activity. if solstone's check of a Safari window's address is cut short, that window's title can still go into activity. the solstone extension doesn't use this list. limits are listed under the setting.

### Changed

- the app names and window titles from activity now go into your journal together with your screen from the same moment, instead of on their own.

### Fixed

- if your mac restarted after the solstone app stopped unexpectedly, the solstone extension in Safari, Chrome, Edge and Firefox could keep saying "can't reach the solstone app" while the app was open. the extension now reaches the app again after a restart.

## [2.0.51] - 2026-10-30

### Fixed

- if the solstone extension in Safari was on and the solstone app can no longer check it, the menu bar and settings now say so.

## [2.0.50] - 2026-10-28

### Changed

- the solstone app now tells the solstone extension whether you paused the solstone app or your mac is locked or asleep.

## [2.0.49] - 2026-10-27

### Fixed

- the solstone app now tells the solstone extension that solstone is paused while your mac is locked or asleep, not only when you pause it. thanks @dvanduzer.
- if the solstone app quits unexpectedly or is force-quit, the solstone extension can reach it again the next time the solstone app opens. before, the extension showed "can't reach the solstone app" until you used repair in the solstone app's settings.

## [2.0.48] - 2026-10-25

### Added

- in Safari, you can now share all sites with the solstone extension: choose all sites in the extension's settings, after a separate agreement, and leave out the sites you don't want. sites you add one at a time remain the default, and your list is kept for when you switch back. settings shows you how to allow all websites in Safari's own settings, and checks again when you come back. the popup names how you're sharing and why the page you're on is or isn't shared.
- in settings, a bluetooth headset set to always now shows a note that it stays in call mode, so everything you hear through it sounds like a phone call. thanks @dvanduzer.

### Fixed

- when someone ends a Screen Sharing session with your mac, your journal no longer gets a run of one-second segments. thanks @dvanduzer.

## [2.0.47] - 2026-10-24

### Changed

- the names of the apps you use and their window titles now go into your journal whenever screen and system audio are on, even if activity was off before. browser addresses go in too once you allow accessibility for activity. activity starts and pauses with screen and system audio. in settings, you can turn activity, window titles or browser addresses off, or keep activity on while paused or with screen and system audio off.

### Fixed

- a microphone that sends a moment of complete silence, as some audio interfaces do when plugged back in, no longer loses its sound for up to five minutes afterward. thanks @dvanduzer.

## [2.0.46] - 2026-10-24

### Added

- the setup window's night sky now has gold stars, a brief meteor shower and an aurora.


## [2.0.45] - 2026-10-22

### Changed

- changing the mac's default input or output, like putting on a headset, no longer interrupts a chosen microphone for a moment. on an interface with more than two inputs, only the input you pick goes into your journal, and nothing from it does until you pick one in settings. thanks @dvanduzer.

### Fixed

- very quiet sound, like a voice from across the room, now reaches your journal unchanged. before, the solstone app replaced it with silence.

## [2.0.44] - 2026-10-21

### Fixed

- something pretending to be your journal can no longer make the solstone app forget its pairing. it now checks that it's talking to your journal before acting on a refusal (a security fix).
- if your journal keeps refusing this mac, the solstone app now stops trying to reach it until you pair again.
- you can set a disconnected bluetooth microphone back to "when another app uses it" after choosing "always" or "off". thanks @dvanduzer.

## [2.0.43] - 2026-10-20

### Added
- Apple Passwords, Bitwarden, Dashlane, LastPass, KeePassXC, Keeper and Proton Pass now join 1Password among the apps whose windows are kept out of your journal by default. if you set up before this version, they're added to your excluded apps once, and you can remove any of them in settings. a password manager you use inside your browser is part of the browser, so it isn't kept out.

### Changed

- in setup, the app's name at the top of the window sits on its own small label, so it stays easy to read at any time of day.
- the screen step in setup now says where what you share stays, and which apps are left out.

### Fixed

- the setup window's sun runs all the way up behind the window buttons, with no plain bar across the top.
- Return now continues on the microphone and screen setup steps.
- while the journal app is still setting up your journal, the solstone app's setup window now waits for it instead of saying it couldn't reach your journal.
- during setup, the solstone app no longer stops responding while your mac asks whether it can find devices on your local network.
- while the journal app is still setting up your journal, the solstone app's settings now says it's still being set up.

## [2.0.42] - 2026-10-19

### Added
- add app names, window titles, browser addresses and active or idle time to your journal with the optional activity source.
- when the journal app hands setup to the solstone app, you can cancel the local thinking download or try it again from the download progress at the bottom of the window. if speech recognition's download fails, you can try it again there too.

### Changed
- the setup steps have a new look, with progress dots and a step count, a back button and a larger microphone level.

### Fixed

- if you start a new journal while the solstone app is already connected to one, it now says so and keeps that connection.
- after you pair with a pairing link, the last setup step's heading says you're connected to your journal, instead of still asking you to connect.
- after your journal shows its mark on the journal app's icon, the solstone app no longer tries to install the journal app again when you create or reconnect a journal on this mac.
- when your mac account can't add apps to Applications, setup and settings now tell you how to install the journal app yourself, with a link to download it. settings no longer sends you to an administrator account.
- once this version is installed, after you enter an administrator's name and password to update the solstone app, the update installs and the app restarts, instead of asking you to press install again.

## [2.0.41] - 2026-10-19

### Changed

- adding a mac to a journal you already have no longer downloads and opens a second journal app, and setup creates a journal on this mac only when you ask.

### Fixed

- during setup, the solstone app comes to the front when the journal app hands setup to it or when you open a pairing link, and the window stays in front after the local-network question, so a system prompt closing doesn't leave another app over it.
- on a mac account that can't add apps to Applications, setup now says, before it downloads anything, that the journal app couldn't be installed, instead of saying it couldn't reach your journal.
- if the solstone app was newly paired and hadn't taken anything in yet, settings no longer shows "couldn't add this to your journal".

## [2.0.40] - 2026-10-18

### Added

- with the latest journal app on this mac, setup now continues through both apps before opening your journal in the browser. you can turn on the microphone, then screen and computer sound, with a live check before continuing.

### Changed

- pairing links now open the pairing form with the link filled in. you choose when to connect.

### Fixed

- macOS no longer warns that solstone tried to access data from other apps each time solstone starts. before, solstone tried to make folders for Chrome and Edge even if you had never opened them, and macOS blocked it.

## [2.0.37] - 2026-10-17

### Added

- choose a keyboard shortcut in settings to pause and resume from any app.
- a screen that stops coming through now shows a warning in the menu.
- microphone settings now help you check access and connections when no microphone is available.

### Changed

- in settings, the permissions tab now shows whether screen and microphone intake is on, paused or off, with a small level that moves while microphone intake is on. you can pause everything from there, and each permission names where to find it in System Settings. before, a granted permission only said "all good".

### Fixed

- if you switch on screen recording for solstone in System Settings and choose "Later", the permissions tab now notices and offers to restart solstone. before, it kept saying "waiting for permission in system settings..." until you reopened solstone yourself. while it waits, it also offers to open System Settings or reopen solstone.
- if you use more than one screen and one of them can't start, the others now keep going into your journal. before, one screen that couldn't start stopped them all.

## [2.0.36] - 2026-10-16

### Changed

- when you pair, the solstone app now tells your journal this is a mac, so what this mac adds is kept under "macos". before, a newly paired mac's additions were kept under "device". a mac you've already paired keeps the name it has.

## [2.0.35] - 2026-10-15

### Fixed

- security fix: app updates now check each download address before connecting. before, a redirected update download could contact another website and reveal that you were checking for updates.
- you can now remove a microphone that isn't connected from the microphone list in settings, instead of a connected one. before, removing a connected microphone didn't stick: it came back the next time settings opened, at its default setting. if a microphone you removed connects again, it's added back at its default setting.
- the menu bar and settings no longer show a red error about a past segment. before, the error could stay for as long as you were paused, and "try again" did nothing while paused.
- "last added to your journal" in settings now updates when a page from the solstone extension reaches your journal, too. before, it updated only for the solstone app on this mac.
- if your mac couldn't turn "start at login" on or off, or couldn't save a change you made, settings now says so, and the menu bar no longer shows it as a red error. before, the error took over the intake status in the menu bar and settings, its "try again" button couldn't help, and the message about saving suggested restarting solstone, which wouldn't have saved it.

## [2.0.34] - 2026-10-13

### Added

- the solstone app on your mac now steps aside while Netflix, Disney+ and other supported streaming video is on screen, so that video no longer goes black: screen, system audio and microphone intake pause together and resume on their own. a short note of the service and window title goes into your journal.

## [2.0.33] - 2026-10-13

### Added

- the solstone extension now works in Safari on this mac, with Safari 18.4 or later. it comes with the solstone app: to turn it on, check solstone under extensions in Safari's settings, or press the "open Safari settings" button under sources in the solstone app's settings, which also says whether it's on. it takes in nothing from private windows, even if you let Safari run it there.

### Fixed

- the solstone extension now keeps its connection to the solstone app. before, it could lose it, and nothing new from that browser went into your journal for up to a minute.

## [2.0.32] - 2026-10-12

## [2.0.31] - 2026-10-10

## [2.0.30] - 2026-10-10

### Fixed

- if your journal runs on this mac, settings now finds it and asks you to confirm your journal's mark. before, on some macs, after you moved to a new mac or pressed disconnect, settings showed a journal on another device at an address like 127.0.0.1:50020, and re-link asked for a pairing link from a journal at that address, where no journal was.

## [2.0.29] - 2026-10-09

### Fixed

- re-linking the solstone app to the journal on this mac now asks you to confirm your journal's mark, then what's waiting goes into your journal. before, if the app had tried to link by itself at startup and couldn't, a re-link could finish without asking, and nothing went into your journal until the app restarted.
- when re-link can't link to the journal on this mac, settings now says why, such as your journal not responding or this mac not being able to read its saved connection. before, each of these read "couldn't connect to your journal. try again.", and a mac that was already linked said nothing.
- when this mac is set up for a journal somewhere else, re-link now says it needs a pairing link from that journal, instead of only showing the place to paste one.
- copy diagnostics now reads everything again when you press it, with the time it was read, and includes how your recent linking attempts ended. before, it copied what the panel showed when you opened it.
- when the solstone app on your mac moves back to your local network from the relay or a vpn, it now keeps the new local connection. before, it could drop that connection a moment after moving, cutting off anything on its way to your journal, and connect again.
- the solstone app now saves your journal's current addresses each time it connects, so once it has connected after your journal's address changes, it keeps using the new one without pairing again. this needs your journal to be up to date too. a journal on this mac is unaffected.


## [2.0.28] - 2026-10-08

### Fixed

- the question about replacing a device is now skipped when your journal lists no other paired device. it still appears when another device is listed.

## [2.0.27] - 2026-10-07

### Added
- after you pair the solstone app with your journal and confirm its mark, the solstone app asks "is this replacing one of your devices?" you can keep both, or choose the device this mac replaces. the device you choose loses access to your journal.

### Changed
- a bluetooth headset no longer sounds worse just because the solstone app is open: its microphone goes into your journal while another app, such as a call app, is using it, or always if you choose. each headset still set to always switches to this the first time this version sees it connected; you can change any headset in settings.
- there's no longer a limit of four microphones going into your journal.

### Fixed
- pausing now stops audio from going into your journal right away. before, a little more audio could go in while the segment finished.
- turning a microphone off in settings now stops its audio from going into your journal right away, and turning one on no longer needs you to restart the solstone app. before, a microphone you turned off kept going in until you turned off all audio.
- audio no longer goes missing where one segment ends and the next begins. before, about a tenth of a second could be lost at each change, and the next segment started with silence in its place.
- when your mac's audio system restarts, system audio intake resumes within seconds. before, it could stop for more than a minute while the solstone app still looked fine.
- when a microphone disconnects and comes back, its audio intake now resumes on its own. if a microphone or system audio keeps failing to restart, the solstone app keeps trying instead of waiting for you to pause and resume, and the menu names what isn't coming through.
- unplugging a microphone, turning one off, or having none connected no longer shows "audio may be incomplete for this segment."
- if you use an audio device that combines several inputs, the solstone app now opens normally. before, it quit as it opened.
- if the solstone app quits unexpectedly, audio up to about a second before the quit is kept. before, that segment's audio couldn't be read, or was cut off where its screen frames ended.
- after a gap in audio, the sound that follows now stays at the time it happened. before, it could be placed earlier.
- holding the solstone menu open no longer stalls audio and screen intake.
- on a slow network, like a café's wifi, connecting to your journal through the relay now gets enough time to finish. before, the solstone app could give up a moment before it would have connected.
- quitting the solstone app while it's asking you to confirm your journal's mark now quits it. before, intake stopped but the solstone app stayed open, and logging out or restarting your mac could be refused.

## [2.0.26] - 2026-10-06

### Fixed
- a pause now lasts until you resume it, or until the time you picked runs out, even if the solstone app quits or your mac restarts. before, any restart ended the pause.

## [2.0.25] - 2026-10-05

### Changed
- internal updates. how you use the solstone app on your mac is unchanged.

## [2.0.24] - 2026-10-04

### Changed
- status no longer names your journal by its address. status, the journal window, and journal settings show the mark's two words once you have confirmed it, and "your journal" before that.

### Fixed

- when this mac has lost its journal link, including after moving to a new mac, status and journal settings now say it isn't linked and point you to re-link. before, status said it was connecting while nothing reached your journal.
- if you open the journal app after the solstone app, journal settings now find your journal when you come back to them. before, they kept offering to create one until you reopened settings.

## [2.0.23] - 2026-10-03

### Added
- "about solstone" now shows the versions of the solstone app on your mac and of your journal, and the system each one runs on, in a short block with a copy button, so you can paste it when you ask for help. settings shows the same block, and a problem report includes it.

### Changed
- updates settings now show your paired journal's version and help you open its app on this mac or find update instructions. solstone and your journal update separately.
- update actions name the app that restarts, and settings explain when automatic checks are off.

### Fixed
- if the extra private-window check is on and its Accessibility access check fails, it now joins the menu-bar attention badge, even with Settings closed. its Settings action opens the option. its notice clears when reads work again or you turn the option off.
- a microphone or system audio track is no longer removed when no speech is found in it, so quiet speech the check missed stays in your journal. with "silence music in system audio" on, speech right next to music is no longer silenced along with it.
- when a microphone disconnects and comes back, or system audio recovers after an interruption, the audio from before the interruption is kept, and the audio after it keeps going into your journal.
- update controls now refresh when the updater finishes a session. the last-check time refreshes even when another check finds the same result.
- when your journal is slow but the connection still works, the solstone app on your mac no longer reconnects over and over. it reconnects when the connection is actually lost.
- a large upload over a slow connection no longer stops after ten minutes.
- when a segment can't be sent because it's too large for your journal or its files can't be read, the menu now says so and status shows how many segments are kept on this mac. before, it looked like your journal couldn't be reached.

## [2.0.22] - 2026-10-02

### Added

- the private-browsing setting can also keep private windows in Safari, Chrome, Edge and Brave, set to English, out of your journal. it is off unless you turn it on, and turning it on is the only time the solstone app on your mac asks for Accessibility access (called Device Control and Data Access on macOS 27). the app uses that access only to read the window titles these browsers give to accessibility tools, and to check that the access works; those titles stay on your mac.

### Fixed

- when a new segment started, every five minutes, its first frame could include windows you keep out of your journal: windows of excluded apps, windows matching a title pattern, and Firefox private windows. a new window in an app you were already using could also show for a few seconds before it was kept out. now excluded apps and Firefox private windows are kept out from the first frame, and a window matching a title pattern within about a second. those frames may already be in your journal.
- you can press Escape to leave the journal mark question unanswered.
- with VoiceOver on, settings and the journal window no longer read out hidden labels meant for automated testing between the real controls.
- while a pairing waits for you to confirm your journal's mark, the status and journal pages in settings say so, and the menu-bar icon shows that something needs you. before, they said the connection to your journal wasn't ready.
- the solstone app on your mac now keeps its connection to your journal through short network stalls. a pause of a few seconds on wi-fi, a vpn or the relay used to make it reconnect several times in a row, and anything on its way to your journal at that moment had to start over.
- changing networks, or a vpn starting up, no longer interrupts a connection to your journal that still works.
- when you pair this mac again while the journal it was paired with can't be reached, the new pairing now takes effect right away. before, it could keep trying the old one until the app was restarted.
- the menu no longer shows "offline (saved locally)" while something on its way to your journal starts over on a connection that works.
- when the solstone app on your mac has fallen back to the relay or a vpn, it now tries to reach your journal over your local network again within ten minutes, or right away when your mac changes networks, and moves back if it can. anything already on its way to your journal gets up to two minutes to finish on the old connection, then starts over on the new one.

## [2.0.21] - 2026-10-01

### Changed

- when this mac disconnects or pairs again, and it can reach your journal, it asks the journal to drop this mac's old entry from the devices list. this mac now asks you before it switches to another journal.

### Fixed

- this is a security fix: after you pair with a journal, nothing from this mac goes into it until you confirm it's your journal: confirm its mark, or choose "continue anyway" when the mark can't be checked. before, what was waiting on this mac could start going to the journal as soon as pairing finished, even to a journal you then said wasn't yours. if you close settings before you answer, the menu says "confirm your journal's mark" while this mac can reach your journal, and choosing that asks again. if this mac was already paired before this update, you won't be asked.
- if a moment changes on its way into your journal, the changed files stay on this mac for another attempt.
- after you change time zones, each new moment goes into your journal under the time zone your mac is set to when that moment starts. a moment already underway keeps the time zone it started in.
- when the clocks go back an hour, moments from the repeated hour now reach your journal. before, some of them could stay on this mac.
- right after you switch journals, the mark you're asked to confirm is now always the new journal's. before, it could briefly show the previous journal's mark.

## [2.0.20] - 2026-09-30

### Fixed

- changing your language or calendar settings no longer puts moments under the wrong date.
- an unfinished moment is kept if a new one would use the same folder.

## [2.0.19] - 2026-09-29

### Added
- the solstone app on your mac now has a setting, "keep confirmed segments for debugging". when it is on, segments your journal has confirmed are moved to a separate folder on this mac instead of being removed, and they build up until you delete them yourself.

## [2.0.18] - 2026-09-28

### Changed
- "check my setup" no longer shows a "command line tools" row. for the command line, open the journal app and choose "open admin terminal" from its journal menu.

### Fixed
- the "automatic updates" checkboxes and the "how often" menu in "updates" now show your change as soon as you make it. before, the boxes kept showing the old setting even though your change was saved, and each further click changed the setting again. if you clicked either box, check how each one is set now.

## [2.0.17] - 2026-09-26

### Fixed
- reaching your journal at a public address now works when your mac is on a network that only uses IPv6. before, the solstone app couldn't reach your journal there.

## [2.0.16] - 2026-09-25

### Added
- if your mac can't reach your journal, the solstone app now shows which addresses it tried. settings also shows your journal's addresses and how the app reached it.

### Changed
- the private-browsing setting now names the one browser whose private windows showed private mode in the title this setting reads on the mac: Firefox 156, set to English. Safari 27, Chrome 154, Edge 153 and Brave 153 don't show it there, and other browsers are not matched, so private windows in those reach your journal. the match uses English wording, so Firefox set to another language may not match. private windows you opened in Safari, Chrome, Edge, Brave or another browser, or in Firefox set to another language, may already be in your journal. to keep every window of a browser out of your journal, add that browser to the excluded apps in privacy settings.
- the solstone app now removes a segment from this mac as soon as your journal confirms it has it, or that you removed it from your journal. that includes audio the app had marked as unreadable, which never went into your journal. the setting for how long to keep segments is gone. anything an earlier version kept, and the folders it left behind, goes on the first sync after this update, once your journal has confirmed it.

### Fixed
- the private-browsing setting no longer keeps an ordinary window out of your journal just because its page title contains "private" in Safari, "incognito" in Chrome or "private browsing" in Firefox, as in a page about private equity. those windows were kept out even though they were not private.

## [2.0.15] - 2026-09-24

### Fixed
- a correction to the 2.0.14 notes about the security fix: they said only the solstone app can use its connection to your journal, and that went further than the fix does. before 2.0.14, other apps and web pages on this mac could reach your journal through that connection, with the same access you have. since 2.0.14, that connection only opens for requests carrying a key the solstone app makes each time it starts. if something in your journal, such as an image, points at another program running on this mac, the solstone app can still pass that key to that program, which could then use it to reach your journal.

## [2.0.14] - 2026-09-23

### Fixed
- this is a security fix. other apps and web pages on this mac could reach your journal through the solstone app's connection to it. now only the solstone app can use that connection.
- pairing no longer waits about a minute on an address where your journal can't be reached before it tries the next one. it moves on after a few seconds.

## [2.0.13] - 2026-09-20

### Changed
- pairing this mac directly with your journal now works at a public address, not only one on your own network. the link still proves it's your journal, and this mac still checks that before trusting anything.
- the private-browsing setting no longer says it detects private windows in Safari, Chrome and Firefox. no browser has been confirmed to show private mode in its title on the mac, so the setting now says a private window may reach your journal, and that it can keep out an ordinary window whose title has words like private or incognito. this release corrects what the setting claims, not what it does: private windows may already be in your journal, and can still reach it. to keep every window of a browser out of your journal, add that browser to the excluded apps.

### Fixed
- pairing and sync failure messages no longer say that reaching your journal directly needs the same wi-fi, a vpn, or a paid service.
- the menu bar's settings row now keeps showing that your paired journal can't be reached when it is offline, instead of going back to just "settings…".
- if a large upload still failed, this resolves it. the solstone app on your mac dropped the whole connection to your journal partway through, not just that upload, and started the upload over.

## [2.0.12] - 2026-09-18

### Changed
- when your journal is on the same mac, "open journal" now opens it in your browser. the built-in window is still used for your journal on another device.

### Fixed
- the journal window now says what's wrong and what you can do about it, instead of "isn't connected yet". and it keeps the page on screen while its connection to your journal comes back, instead of going blank.
- pairing confirmation no longer completes on its own when your journal's mark can't be checked in time; you can choose to continue anyway or cancel pairing.
- adding a device to your journal now shows your journal's mark the whole time you're pairing, next to the qr code, so you can compare it with what the new device shows.
- before your journal has a mark of its own, settings and the add-a-device window now show the placeholder mark instead of empty space.
- before your journal has a mark of its own, settings' found-an-existing-journal step now shows the placeholder mark instead of empty space.
- the menu bar no longer says "set up your journal" when your journal is paired but can't be reached for a moment. it says it's connecting, or that it can't reach your journal right now.

## [2.0.10] - 2026-09-16

### Changed
- the exclude list now lets you pick which currently open apps to keep out of your journal, so the saved name matches what the app calls itself while running. typing a name is still available as a fallback, but only takes effect on an exact match against the name the app reports while running.

### Fixed
- clicking macos's own Stop Sharing control used to leave screen intake in the solstone app running anyway, which could block protected video (like the Apple TV app) from playing. the solstone app on your mac now honors Stop Sharing, and screen intake stays stopped until you start it again.

## [2.0.9] - 2026-09-15

### Fixed
- when audio in a segment could not be read, the whole segment used to be lost. its screen frames now still go into your journal, with a note that the audio was lost.
- uploading a large segment no longer drops the connection to your journal partway through. it now keeps going as long as the upload is still going into your journal.
- one segment that keeps failing to upload no longer holds up everything behind it. the solstone app on your mac now moves on after three tries, then tries that segment again later, instead of waiting up to half an hour on it.
- when your journal cannot read one day, the status now says so and names the day, instead of reporting that your journal can't be reached.
- when part of what you shared could not be read, the solstone app on your mac used to say everything had reached your journal, but now it keeps trying.
- when freeing space, details accompanying your media stay in place, along with audio that has not reached your journal.

## [2.0.8] - 2026-09-14

### Changed
- when a request to your journal ends early, diagnostics in settings help now show whether the connection was already full or your journal ended the request. both used to look like the network dropping.

## [2.0.7] - 2026-09-13

### added
- read recent logs from settings help, then save a copy.

### changed
- microphone and screen with system audio now run independently, and what you share through either goes into your journal. their switches live under inputs in settings and apply right away; when a switch is on, solstone starts that source as soon as you grant permission.
- when nothing is going into your journal, the menu bar and settings now say whether both sources are off, a permission is still to grant, or a source failed to start. when a setting can resolve the issue, the status links straight to it.

### fixed
- a recent update left both sources turned off, so nothing new was going into your journal, and settings still reported that your setup was ready. this release restores both sources once on affected installs. if only one source was off, it stays off.
- anything you shared while a sync was already in progress used to wait for the next sync to reach your journal. solstone now sends it to your journal as soon as the sync in progress finishes.
- after solstone had been running a while, it could lose its connection to your journal and report that "the network connection was lost" even though both apps were on the same mac. this release fixes that same-mac connection failure.

## [2.0.6] - 2026-09-12

### Fixed
- opening your journal in the solstone app could stay on the loading screen. if you ran into that, this resolves it.

## [2.0.5] - 2026-09-12

### Changed
- nothing changed in the solstone app itself. this release keeps it on the same version as the journal app, which shipped its own update the same day and carries its own notes.

## [2.0.4] - 2026-09-12

### Added
- settings now lets you choose your sources: microphone, screen and system audio, or both. what you share through them goes into your journal.
- the menu bar shows which sources are running, and you can start and stop them there without opening settings.

### Changed
- each source runs on its own permission, so granting one is enough to start. if the other is still missing, settings names it and the first one keeps running.
- granting screen permission no longer restarts solstone on a countdown. settings tells you the permission landed and leaves the restart to you.

### Fixed
- quitting the solstone app now finishes closing it instead of leaving the process running.

## [2.0.3] - 2026-09-11

### Added
- settings now has a "report a problem" button that opens support with your app version, macos version, and recent diagnostic details.

### Changed
- settings keeps your paired journal visible, with separate connection and sync status, an "open journal" button, and short explanations when something can't be added to your journal.

### Fixed
- on audio interfaces with more than two inputs, microphones beyond the first input are no longer missing from your journal. all inputs are mixed together. contributed by David Van Duzer.
- retry in settings now starts a fresh attempt when the connection to your journal is stuck. the app also continues recovering if a replacement connection fails.
- settings no longer asks you to paste a pairing link after it has already paired with a journal on the same mac.
- quitting the solstone app now keeps it closed even if shutdown is interrupted partway through.

## [2.0.2] - 2026-09-11

### Added
- settings now has a "report a problem" button that opens support with your app version, macos version, and recent diagnostic details.

### Changed
- settings keeps your paired journal visible, with separate connection and sync status, "open journal," and recovery controls. connection status is green when connected, yellow while actively connecting, and red when the app cannot connect. pairing confirmation no longer adds a competing yellow warning.

### Fixed
- on audio interfaces with more than two inputs, microphones beyond the first input are no longer missing from your journal. all inputs are mixed together. contributed by David Van Duzer.
- retry in settings now starts a fresh connection attempt when the connection is stuck.
- when something can't be added to your journal, settings now shows a short explanation instead of raw error-page text.
- menus, permission instructions, and update messages now use the solstone name. new macos downloads use it too.
- settings no longer shows the manual pairing-link field after the app has already paired with a journal on the same mac.

## [2.0.0] - 2026-09-08

### Added
- settings now shows when something was last added to your journal and whether the journal version is current or last known. it also includes diagnostics you can copy when you need help.

### Changed
- the app is now called the solstone app, with a new icon and a menu bar mark that makes its current state easier to tell at a glance.
- permission prompts now explain that what you share from your screen, microphone, calls, and media lands in your journal.
- chat notifications and their setting have been removed. notifications about app updates still work as before.

### Fixed
- after pairing, the solstone app no longer keeps trying stale connection details when the way it reaches your journal changes. settings also returns to journal discovery when a saved journal location is no longer valid.
- iPhone and iPad microphones now stay off until you turn them on, even when your Mac reports their connection differently. the first input from a multichannel audio interface is no longer mistaken for silence.

## [1.4.16] - 2026-08-02

### Changed
- sol now reaches your journal on your own mac over your private network, the same way it reaches it on any other computer. if your journal was set up before this version, sol moves it over on its own the first time it connects after launch, and there is no pairing to redo.
- your own mac is no longer listed as another device. when your journal lives on the same mac as sol, sol shows it as home.

### Fixed
- pairing your journal on your own mac no longer reports success before sol has actually switched over to it. if the switch does not go through, sol says so instead of showing a journal it is not using yet.

## [1.4.12] - 2026-07-30

### Changed
- if sol can't reach a journal at an address you entered by hand, the message now says just that and asks you to check the journal is running and reachable. it used to send you to Local Network permission in System Settings, which was often the wrong place to look.

### Fixed
- pairing another Mac to your journal now works. some journals hand out a pairing link that connects directly over your local network instead of through the relay, and sol used to turn those down without trying.
- clicking a link while viewing your journal in sol no longer leaves "opening your journal…" sitting on top of a page that had already loaded.

## [1.4.11] - 2026-07-29

### Fixed
- your private link now recognizes when a connection has quietly gone dead, even though it still looks connected, and reconnects instead of hanging. reported by Dave Smith.

## [1.4.10] - 2026-07-28

### Added
- the menu bar icon now shows an attention badge when an update is ready or an update check didn't go through, and settings marks a permission that still needs your ok the same way. one badge covers everything that needs your attention, and the menu names it without repeating itself.
- sol now tells you once, quietly and without a sound, when a new version is available. it won't announce that same version again, and clicking the notification opens the updates tab in settings.

### Changed
- sol now downloads updates in the background by default, so a new version is ready when you decide to install it. installing is still your call. if you turned background downloads off, they stay off. the setting lives in settings under updates.

### Fixed
- the permissions screen reads your real microphone setting instead of saying it couldn't check. a microphone sol has never asked about now offers to ask, and one that is off or restricted says which. reported by Dave Smith.
- a microphone you have already allowed no longer makes "check my setup" report that some setup checks are unavailable. reported by Dave Smith.
- change your microphone setting while sol is running and the menu bar icon and the permissions screen now agree about it, instead of one saying allowed while the other still asks for it.

## [1.4.9] - 2026-07-25

### Added
- opening your journal from sol's menu or a notification now shows it in a window inside sol instead of your browser. the window uses your current journal connection and shows when it is waiting, loading, ready, or needs a retry.

### Fixed
- clicking a notification while your journal is unavailable now opens the journal window and waits for the connection instead of doing nothing.
- connection errors that might be temporary no longer make sol forget your journal pairing.


## [1.4.8] - 2026-07-24

### Fixed
- your private link reconnects after your mac locks, sleeps, wakes, or comes back from a network blackhole. reported by Dave Smith.
- your private link now prefers the direct home-network path before trying the relay. reported by Dave Smith.
- your private link can still reach your journal when a VPN is up and the home-network address only works through it. reported by Dave Smith.
- sol now picks back up on its own after your mac sleeps and wakes. before, it could stay paused until you restarted it.

## [1.4.7] - 2026-07-16

### Added
- "create your journal on this mac" now gets the journal app for you in-app, over the same signed and verified path sol already uses for journal migration, then connects once your journal is ready.
- if a journal from an earlier install is found on this mac, sol names it and offers to install the journal app to bring it back online, adopting it in place at its original location.
- when sol is on but no journal is set up yet, the menu bar icon shows an attention badge so first-run setup is easy to spot.
- settings has a new "check my setup" panel: it reports, in plain language, whether sol, the journal app, your journal link, permissions, and the command-line tools are each in place, with a fix action where one exists — one screenshot now tells support the whole story.

### Fixed
- sol now finds its way back to your journal on its own after your network changes, like moving between Wi-Fi and ethernet or a VPN going up or down. previously sol's private-link connection could look connected while nothing new actually reached your journal, and only restarting sol would fix it. sol was still taking in your day alongside you the whole time, so this was easy to miss.
- after re-checking your journal link, sol keeps its ongoing health check running; before, that check could stop for good, so a private link that quietly went unhealthy might not be noticed or recover until sol was restarted.
- when sol runs from anywhere outside Applications, it now says so honestly and offers to move itself there, so macOS can remember its screen recording permission.
- sol now notices when your journal already holds part of your day and stops sending it again. before, sol could quietly keep re-sending things your journal had already received, using bandwidth and energy it did not need to. nothing was lost, and sol still keeps its own copy until your journal confirms it has one.

## [1.4.6] - 2026-07-11

### Changed
- sol's journal handoff can now be validated against the exact upcoming journal build before release, using the same signed acquisition and trust path as production.

### Fixed
- if macOS opens sol from a temporary location, sol now offers to move itself to Applications and reopen from there so screen recording permission can stick.


## [1.4.5] - 2026-07-05

### Fixed
- the "your journal" panel now shows connected as soon as your journal answers sol's regular check-ins — previously it waited for the first finished recording to upload, which could take several minutes (or indefinitely on a locked screen) while everything was healthy.


## [1.4.4] - 2026-07-05

### Fixed
- the "your journal" panel now reads connection health from real heartbeats when your journal is linked directly (on this mac or by address) — it previously watched the private-link tunnel, which never applies to a direct link, so the panel could say "connecting…" forever while everything was healthy.


## [1.4.3] - 2026-07-05

### Fixed
- during the migration handoff, sol no longer gives up when the journal app is still starting up — it now waits patiently while your journal gets ready, instead of stopping at the first unanswered check.


## [1.4.2] - 2026-07-05

### Fixed
- the migration handoff now allows the journal app the time it needs to prepare its runtime on first launch (the previous two-minute wait could give up while a slower mac was still setting up — a retry always recovered, but now it completes in one pass).


## [1.4.1] - 2026-07-05

### Fixed
- the migration banner's start button is reachable by assistive technologies again (the banner container was hiding its controls from the accessibility tree).


## [1.4.0] - 2026-07-05

### Changed
- sol is now just the app for this device. the journal — the memory sol keeps — has its own app, with its own updates.
- if sol was keeping your journal on this mac, a guided handoff sets up the journal app and hands your journal to it. nothing moves: same journal, same permissions, same pairing. segments are kept on this mac until your journal is back.
- settings show "your journal" — which journal this sol keeps to, its mark, and the connection — in place of the old service tab.
- on first run, sol looks before it asks: a journal on this mac links in one guided step, ending with your journal's mark.

### Removed
- sol no longer carries the journal runtime in the bundle — the download shrinks from about 450 MB to a few MB.


## [1.3.31] - 2026-07-04

### Changed
- the app's wording is refreshed throughout. the menu bar app is now sol, the memory it keeps is your journal, and sol's status reads as plain on / off / paused. permission and setup prompts, and the status spoken aloud for accessibility, are reworded to match.
- updated the bundled solstone journal to 0.6.24 →

### Fixed
- if solstone runs into trouble taking things in or syncing, it now shows that instead of quietly staying on, and a day counts as synced only once its uploads have finished. when solstone can't confirm it's observing along with you, it now says so plainly.
- if you remove a microphone partway through, the audio it already took in still reaches your journal, where before that mic's audio could be left out. when solstone can't finish putting together a stretch of what it took in, it now shows you a banner instead of failing quietly.
- when solstone's live connection to your journal drops, it now notices within a couple of seconds and reconnects. previously it could look connected for up to a minute and a half before recovering.
- chat now reconnects on its own if its live connection goes stale, instead of getting stuck and going quiet.

## [1.3.30] - 2026-07-03

### Changed
- your pairing to your journal now carries over across app updates without a keychain prompt. previously, each update could ask for keychain permission again before solstone could reach your saved pairing.
- while an update downloads in the background, solstone now shows real progress, instead of a screen that could look stuck.
updated the bundled solstone journal to 0.6.22 →

### Fixed
- an update downloading in the background no longer stops solstone from observing along with you. previously it could go quiet until you reopened the app; now it keeps observing through the download and only pauses as the update installs.
- solstone now quits promptly. previously, if it was finishing saving the latest stretch of what it observed with you, closing the app could take up to half a minute.
- if solstone can't read your saved pairing when it starts, it now shows a clear error and a retry button. previously that could leave it looking like it was simply not paired, with no sign that anything had gone wrong.

### Removed
- the sol-mac command-line tool is no longer part of solstone. pairing, connecting to your journal, and setup checks now all live in the app itself, in settings and the menu.

## [1.3.29] - 2026-07-02

### Changed
- updated the bundled solstone journal to 0.6.21 →

## [1.3.28] - 2026-07-01

### Changed
- updated the bundled solstone journal to 0.6.19 →


## [1.3.27] - 2026-06-30

### Added
- after you pair this Mac to your journal, it now shows your journal's mark, a small two-word, two-icon identity, and asks you to confirm it matches the one your journal shows before this Mac connects. if it doesn't match, this Mac disconnects right away and keeps nothing.

### Changed
- pairing this Mac to your journal when the two aren't on the same network is now more reliable. it works through a one-time pairing window your journal opens, and if you start a pairing link before your journal has opened that window, this Mac now tells you the pairing window is closed instead of failing without a reason.
- disconnecting this Mac from your journal is now a quiet, separate action with a short inline confirm, rather than a prominent button.

updated the bundled solstone journal to 0.6.18 →

## [1.3.26] - 2026-06-29

### Added
- this Mac can now reach your journal even when the two aren't on the same network. pair this Mac to your journal once with a pairing link, and from then on it sends what it observes to your journal over a relay sol pbc operates while you're away, and directly over your local network when you're home. it stays off until you pair this way, so nothing changes unless you set it up. the connection row shows whether this Mac is paired and whether it's connected right now, so a saved pairing never looks like a live connection.
- this Mac also sends your journal a small health note alongside its regular check-in, so you can tell at a glance that it's running and keeping up. the note is diagnostics only, its name, version, how long it's been running, and whether it's caught up. none of what it observes with you, no screen or audio, is included.

updated the bundled solstone journal to 0.6.17 →

## [1.3.25] - 2026-06-28

### Changed
- updated the bundled solstone journal to 0.6.16 →

## [1.3.24] - 2026-06-27

### Changed
- updated the bundled solstone journal to 0.6.15 →

### Fixed
- changing or unplugging an audio device while solstone was paused could freeze the app, and the only way out was a force quit. that's resolved, along with a rarer case where solstone could quit unexpectedly around a device change or when it stopped.
- solstone now stops cleanly when your screen locks or your Mac goes to sleep. previously, in some narrow timing cases, it could stay active for a brief moment after the screen locked instead of pausing. that timing gap is closed.

## [1.3.23] - 2026-06-26

### Changed
- the app icon is now the unified sol wordmark, the single mark sol pbc uses across every platform. it sits on the same cream squircle in your Dock.
- updated the bundled solstone journal to 0.6.14 →

## [1.3.22] - 2026-06-24

### Changed
- solstone's icon now sits naturally among the other apps in your Dock, with the same mark. nothing else about the icon changed.
- updated the bundled solstone journal to 0.6.13 →

### Fixed
- the health check in Settings could report "setup needed" on a healthy install before it had actually run. it now reads the same path the rest of the app uses, so a healthy install reads as healthy.
- a blank entry could appear in the menubar menu. it's gone, with no change to what the menu does.

## [1.3.21] - 2026-06-23

### Changed
- updated the bundled solstone journal to 0.6.12 →

## [1.3.20] - 2026-06-23

### Changed
- the "check for updates" controls in Settings now reflect what's actually possible: they're available when a check could do something, and they step back when one is already running, a download is staged and waiting, or your update settings aren't ready. the "last checked" line also reads as a live clock, saying "just now" for the first minute. nothing about how updates install changed, just how honestly the pane reads.
- updated the bundled solstone journal to 0.6.11 →

### Fixed
- after a solstone update, on-device screen analysis (how sol makes sense of what's on your screen, right on your Mac) could stop working until the next restart. it now keeps running cleanly across updates.

## [1.3.19] - 2026-06-22

### Changed
- some wording is clearer and more consistent across the app and the sol command line: "device" in place of "machine," a tidier line for the journal on this Mac, and clearer help text for the private network command. nothing about how solstone works changed, just how it reads.
- updated the bundled solstone journal to 0.6.10 →

### Fixed
- if you had an update download in the background, settings and the menu could still say "up to date" even though the new version was already downloaded and staged, ready to install when you quit. those now honestly reflect a downloaded-and-staged update, so what you see matches what's actually waiting.

## [1.3.18] - 2026-06-19

### Changed
- the menubar status now tells you the honest truth about whether what you're observing is reaching your journal right now. before, the sun icon could look full even when observing was paused, local-only, or stopped. now a full sun means your journal is receiving, a half sun means it isn't, and there's a clear starting state and an error state. the status text in Settings and the Help legend match this too, and the tray status now sits cleanly next to its pause and resume control.
- Help and Settings → Status now show the solstone app version on its own, so it's no longer mixed up with your journal's version.
- updated the bundled solstone journal to 0.6.9 →

### Fixed
- quitting, restarting, and updating solstone are now clean and reliable, including right after an update has been prepared. a normal quit is also no longer mistaken for a crash, so solstone won't relaunch itself when you meant to close it.
## [1.3.17] - 2026-06-18

### Changed
- updated the bundled solstone journal to 0.6.8 →

## [1.3.16] - 2026-06-18

### Added
- solstone now restarts on its own if it ever stops unexpectedly, so observing keeps going without you having to reopen it. the "start at login" toggle also governs this, so turning it on covers both launching at login and restarting after an unexpected stop.

### Changed
- updated the bundled solstone journal to 0.6.7 →
- some iphone continuity microphones (wired and wireless) and aggregate audio devices are no longer observed by default, so fewer microphones are on out of the box. you can turn any of them back on in Settings whenever you like.
- first-time setup now shows a "verifying macOS security integrity" step and is more reliable. it waits for your journal to be fully ready before connecting, and retries a slow first connection instead of failing.

### Fixed
- solstone no longer hangs on startup when an iphone continuity microphone is connected.
- solstone no longer quits when your Mac goes to sleep or locks while audio is being taken in. if it ever happened, just that moment's audio is set aside and observing keeps running.
- solstone no longer quits when you unplug or replug a display, or when a monitor sleeps or wakes. some Macs ran into this on a display change; this resolves it.
- if every display disconnects, or a monitor sleeps while your Mac stays awake, observing now resumes on its own once a display comes back. before, it could stay stopped until you reopened solstone, even overnight.
- after your Mac sleeps and wakes or locks and unlocks, observing now reliably resumes. some sessions could get stuck paused and stay that way until a manual restart; this resolves it.
- the journal card in Settings no longer stays on "upgrade in progress" after a routine update finishes. it now reflects your journal's real running state.
- old bundled journal versions are now cleaned up after an update, instead of leaving hundreds of megabytes behind on disk.

## [1.3.15] - 2026-06-15

### Changed
- updated the bundled solstone journal to 0.6.4 →
- Settings now reads more clearly for bundled and self-managed journals,
  with lifecycle controls tucked under troubleshooting and a last-activity
  line for the bundled journal.
- chat notifications now use the journal's current callosum connection path,
  with the observer key still sent in the authorization header.

### Fixed
- the Updates tab no longer gets stuck on checking when an automatic check is
  already running in the background.

## [1.3.14] - 2026-06-12

### Added
- you can now stop and start the journal yourself from Settings, so observing pauses and resumes when you choose.

### Changed
- updated the bundled solstone journal to 0.5.4 →
- the journal now runs as part of solstone itself instead of a separate background process. quitting solstone now stops the journal too, and the menu, doctor, and Settings show its real status as it changes.
- when an app update is ready, the journal stops cleanly before the new version takes over, so an update never leaves it half-applied.

### Fixed
- the "notify me when sol starts a chat" setting and your system notification permission are now separate, so the setting reflects what you chose rather than the permission state. notifications are on by default.

## [1.3.13] - 2026-06-05

### Changed
- updated the bundled solstone journal to 0.5.2 →

### Fixed
- when an update is available, the Updates tab now reliably offers the download, even if the latest check hasn't come back yet. choosing it re-checks and starts the install for you.

## [1.3.12] - 2026-06-05

### Changed
- updated the bundled solstone journal to 0.5.1 →

### Fixed
- if an app update starts while solstone is active, the current segment is finished before the installer takes over, so the update does not leave it midstream.

## [1.3.11] - 2026-06-03

### Fixed
- the menu and Settings now use the same journal status, so a healthy journal is not shown as stopped in one place and synced in another.
- if the bundled journal needs attention, the menu opens Settings instead of trying to restart from the dropdown. restart now lives in the journal settings pane, where the status reason is visible.
- the app now says journal throughout the menu, Settings, install status, and accessibility labels. the old technical wording is gone.

## [1.3.10] - 2026-06-03

### Changed
- the journal settings stay fully visible and usable in every installer state. if you manage your own journal, you can still see bundled install and failure status while another mode is selected, and switching journal modes no longer cancels an install that's already running.
- app updates and installs no longer get in each other's way. while solstone is installing, automatic update checks hold off so the two don't collide, but you can still check for updates yourself anytime; if an update is waiting, it picks up once the install finishes.

### Fixed
- during a fresh install or an app-run upgrade, solstone now waits for your journal to be fully ready before connecting your observers, so setup no longer moves ahead before the journal can accept them. if an upgrade does hit a snag after the new version is already in place, the status card now reflects what actually happened and points you to the right next step instead of restarting the whole upgrade.
## [1.3.9] - 2026-06-02

### Changed
- updated the bundled solstone journal to 0.4.10 →
- when you stop or pause solstone, or your Mac sleeps or locks, and the last segment's audio can't be read yet, solstone now keeps that segment and tells you, instead of finishing it with screen only. nothing is quietly set aside.

### Fixed
- if a segment finished with its screen but without its audio, even though good audio was sitting on your Mac, that's resolved. a timing issue could finish the segment that was in progress right then before its audio had finished saving; the way solstone finishes and recovers segments was reworked so the in-progress segment is never finished early and its audio is kept with it. this goes deeper than the 1.3.8 reconciliation, closing the same gap at its source. everything stays on your machine, as always.
- for a journal you manage yourself, including one you run from source, the bundled journal now stays up to date through upgrades. some self-managed setups had the journal fall a release behind because the app didn't recognize its own shortcut; it does now.

## [1.3.8] - 2026-06-02

### Changed
- updated the bundled solstone journal to 0.4.9 →
- upgrades now stage and verify the new bundled journal before switching the app over. if staging fails, your current install keeps running instead of being torn down first.
- settings now recognizes journals you manage yourself, including one you run from source. it shows their version without trying to reinstall them or move them to the default journal.

### Fixed
- upgrades run by the app keep using the journal path already configured on your Mac, so a journal outside the default folder stays connected through the upgrade.
- segments no longer finish without audio when valid audio files are still on disk. solstone reconciles those files before the segment is marked complete.
- install and upgrade failure cards now put the summary first, keep retry nearby, and leave the details available for support.

## [1.3.7] - 2026-05-31

### Fixed
- upgrading over an older install no longer stops because the `sol` or `journal` shortcut in your shell points somewhere stale. setup now repairs the shortcuts it owns and keeps going.
- sol's background thinking can ask your journal for identity, routines, health, and talent context again. those approved journal tools were being turned away before sol could use them; now they work without widening what sol is allowed to run.
- fresh installs now set up the bundled journal cleanly.
- upgrades can continue when launchd reports a transient service-start error after the bundled journal has actually started and become healthy.

## [1.3.6] - 2026-05-31

### Added
- you can now re-run sol's thinking on any day right from the page. "process now" picks up where it left off; "redo from scratch" starts the day over.

### Changed
- the on-device option is now a single "Local (on-device)" choice, and on your Mac it runs entirely on your machine, including sol's thinking. nothing leaves your machine, with no cloud fallback.
- your journal now tells you plainly whether it's caught up. the stats and health pages show an honest "is my journal caught up?" answer, plus a "days that need a hand" list for any day sol can't finish on its own, like one with corrupted media or a step that keeps failing. catch-up runs on its own in the background and never leaves older days behind.

### Fixed
- your journal no longer shows finished work as still pending. days that hit an earlier error but later completed were being counted as outstanding, so the backlog looked larger than it was. the count now reflects what's actually still incomplete.


## [1.3.5] - 2026-05-30

### Added
- you can now reach your journal from your phone or laptop even when they're away from your home machine. a single connections page shows how you connect, your network access, and your paired devices. pair a new one with a fresh code, give each device a name, and remove any device with one tap.
- the local model that runs entirely on your machine can now take in images as well as text. nothing new leaves your machine.

### Changed
- the local model now stays ready in the background instead of starting on demand, so sol doesn't wait on it; fresh installs start it reliably the first time, and downloading a model shows real progress.
- update status is now a first-class signal. the Updates row in Settings and the menu flag when an update is waiting or a check didn't go through, and clear once you're current.

### Fixed
- the health panel in Settings now shows each individual check, so you can see exactly which permission or service needs attention. if you saw a single "doctor failed" warning on 1.3.4, you'll now see the specific check instead, with the rest still passing.
- your journal now shows when a moment has been transcribed but not yet thought through, instead of looking finished, and catches those moments up on its own.

## [1.3.4] - 2026-05-27

### Changed
- the bundled solstone is updated.

### Fixed
- your segment audio now stays with its segment. on 1.3.3, if a recording finished in a way solstone couldn't fully process, the segment could reach your journal with its screen but without its audio, even when a good recording was sitting on your machine. now those recordings are kept safe on disk and the segment is marked for another pass instead of going up incomplete.
- the upgrade-failed notice no longer lingers once you're current. if an earlier upgrade ran into trouble, the notice could stay up after the problem was resolved, and an outdated install could stop retrying the upgrade on launch. solstone now re-runs the upgrade when it's behind and clears the notice once you're on the latest.

## [1.3.3] - 2026-05-27

### Added
- a new newsletters page in the sidebar. read the facet newsletters sol writes for you from their own surface, with copy and PDF download.

### Changed
- the bundled solstone is updated. the activity participation tab now renders as a structured list, with attendees and mentioned grouped separately, per-entry provenance, and a "less certain" tag on lower-confidence entries. previously it rendered as a raw JSON block.
- the chat surface gets a small refresh: sol's thinking summary now appears alongside the response when the AI provider returns one, a liveness placeholder shows while sol is working, errors offer a retry, and labels for what sol is doing read in plain language.

### Fixed
- the weekly reflection page now fills in. on busier journals, sol was stopping before it got to the writing, so the page rendered empty. that's resolved.
- a name that only appeared in a transcript, without other corroboration, no longer surfaces as a meeting attendee on the activity participation tab. it shows up under "mentioned" instead.
- some of sol's background work running through google could fail silently on the default configuration. a request-budget calculation was landing one over the supported maximum, rejecting every call; the calculation is corrected.
- sidebar labels for apps like "transcripts," "activities," and "settings" no longer truncate when the sidebar is expanded.

## [1.3.2] - 2026-05-26

### Fixed
- solstone now recovers automatically when segment rotation stalls after pause/resume, so your journal keeps receiving uploads without needing to quit and relaunch. previously, on rare occasions, the app could appear to be recording while no new segments reached your journal until the app was restarted.

### Changed
- the journal setup tab now shows an attention badge when the bundled solstone install is outdated, and the upgrade action is highlighted so it is easier to find.

### Removed
- legacy self-signed dev-loop targets — `make bundle`, `make bundle-universal`, `make install-app`, `make open`, `make cert`, `make allow`, and the `SIGN_IDENTITY ?= solstone dev` default. these predated the Apple Developer Program enrollment (2026-04-20); the canonical build is now `make bundle-dist` which signs under Developer ID Application with hardened runtime and bundles uv + python. `make run` now launches `solstone.app` from the source tree (was `/Applications/solstone.app`).

## [1.3.1] - 2026-05-24

### Fixed
- per-display segment videos now contain that display's actual pixels. earlier builds always wrote the primary display's pixels into every per-display file, so anyone running solstone on a multi-display Mac was recording the wrong screen until now.

## [1.3.0] - 2026-05-22

### Added
- you can now run sol's on-screen analysis entirely on your own Apple Silicon Mac. choose the on-device option in settings, and the part of sol that makes sense of what's on your screen runs locally, with nothing about those frames going to a cloud provider. it's opt-in, vision-only for now, and needs a Mac with at least 16 GB of memory. a one-time model download happens the first time you turn it on.
- the menu bar now tells you when the journal needs attention and gives you a recovery path from the app.
- you can now power sol with your Anthropic or OpenAI account without installing anything separately. enable the provider in settings and paste your key, and solstone installs what it needs on its own.

### Changed
- the timeline view is rebuilt. it fits any window width, shows where each entry came from with a link to that day, and refreshes in place as new days roll up.
- long todo lists load faster. solstone now shows a focused first screen with a "show more" control, instead of rendering the entire list up front.
- pairing a phone is more reliable, and the paused state in the menu now reads "paused - 8 min left" so you can see at a glance when sol resumes.

### Fixed
- videos and audio in your journal that wouldn't play now play correctly, with a clearer message on the rare file that still can't.
- when transcription hit a dense stretch of speech it could fail outright; it now recovers on its own, and segments that did fail are surfaced instead of disappearing silently.
- pages occasionally got stuck loading on a cold start, and the paused and error menu-bar icons had lost their sun in 1.2.1. both are resolved, alongside internal stability improvements.

## [1.2.1] - 2026-05-18

### Changed
- the bundled solstone is updated. results are more consistent across AI providers, and your provider-tier defaults move to each provider's current model. nothing about how you use solstone changes.

### Fixed
- a name from your own contacts could be written into your journal as if it had appeared on your screen, when sol had little else to go on for a frame. that no longer happens.
- on a rare frame, sol could write a long run of repeated text into your journal. that output is now bounded before it's saved, and normal entries are unaffected.
- when sol fell back to its backup AI provider for a screen or document, the image wasn't reaching the provider, so the journal entry was a guess instead of grounded in what was on screen. the image now reaches every provider.
- updating solstone on a Mac that already had it installed could fail partway through. some upgrades over an existing install hit this — this resolves it, and updating now completes cleanly.


## [1.2.0] - 2026-05-17

### Added
- a plain-language data-flow page now ships with solstone. it lays out what's sent to your AI provider for each task, what stays on your machine, and the Article 8 covenant for what is never sent. linked from setup, the install guide, and the readme.
- first-run setup now walks through how to power sol: a hosted key to start, your own provider account (a developer key, not a consumer chat plan), and where local-only is headed.

### Changed
- installing solstone now happens inside settings → journal, not a separate window. pick the bundled solstone or connect to your own, see each step as it runs with a details view, and a single badge points you to whatever still needs attention. when it finishes, an "open journal dashboard" button opens it on your terms instead of a browser opening on its own.
- the menubar and settings wording now follows one model: your observers experience your day along with you, and everything goes to your journal, where sol keeps it. clearer language for what each part does. nothing about how solstone works changed.
- bundled solstone updated. fresh setup is clearer, the starting nav rail comes ready instead of blank, timezones resolve correctly on Macs, and help points to support.solstone.app.

## [1.1.3] - 2026-05-14

### Added
- Failure card now surfaces a **show-details** disclosure with the captured subprocess log (uv stderr, sol setup rendered transcript, or observer-create output) — monospaced, selectable, copyable. Diagnosing a failed install no longer requires Console.app.

### Changed
- Bundled solstone backend pinned to **0.3.2**, which makes `sol doctor` PATH-independent. Fresh-Mac installs no longer need a launchctl-PATH workaround.
- `uv tool install` now passes `--refresh` so freshly published solstone versions install reliably from the first attempt (no stale PyPI index cache).

### Fixed
- Subprocess environment inheritance: `Foundation.Process.environment = nil` did not deliver the .app's PATH to subprocesses in practice. The installer now passes `ProcessInfo.processInfo.environment` explicitly. This was the root cause of `npx_on_path` / `journal_sync` / `port_5015_free` doctor failures in earlier installer builds.

## [1.1.2] - 2026-05-04

### Added
- Updates tab anchored with current version + last-checked line, and surfaces auto-update preferences.
- Polished DMG window layout via create-dmg (brand background, window bounds, icon positions).

### Changed
- Settings switched from `TabView` to `NavigationSplitView` for a native-feeling sidebar.
- Menu-bar icons now ship as vector PDF templates — crisp at any density.
- `SettingsView` seeds its selected tab from init for snapshot stability; snapshot frame widened.

### Fixed
- Menu-bar icons load from the nested SwiftPM `Resources/` subdirectory.
- `UpdatesTabView` no longer shows a duplicate transient block while checking.

## [1.1.1] - 2026-04-29

### Fixed
- `sol-mac` maps a stale-socket connect failure to `app_not_running` cleanly.

## [1.1.0] - 2026-04-28

### Added
- In-app update support with an Updates tab and menu-bar "check for updates".
- Sparkle-based signed update feed integration.
- `sol-mac` IPC over a unix domain socket, including the locked `Codable` wire schema in `SolstoneCore`, the app-side `NWListener` service, and the hidden `_internal-ping` round-trip command.
- `StatusInfo.screenRecordingGranted` and `StatusInfo.microphoneGranted` (additive optional fields) so `sol-mac diagnose` and `sol-mac status` surface real TCC grants over IPC instead of "unknown".

### Changed
- Distribution builds are now packaged as signed, notarized DMGs suitable for direct install outside the App Store.
- `AppState.reloadConfigFromDisk()` is now the cross-process fast path for config reloads.

### Fixed
- Release builds now use the production Sparkle signing key.
- Signing checks are idempotent across fresh SSH sessions by resetting the session keychain search list.

## [1.0.0] - 2026-04-22

### Added
- Initial release of Solstone Capture.
- Continuous multi-display screen capture at 1 FPS.
- System audio plus per-microphone recording with dynamic mic join/leave.
- 5-minute segment rotation, pause with auto-resume, observer sync/retry, startup recovery, and privacy window exclusion.

### Changed
- H.264 recording for browser compatibility.
- Day-based local cache retention instead of size-based cleanup.

### Fixed
- Fresh-install start-at-login registration.
- Clearer local-network permission handling for journals reachable over LAN or Tailscale.
- Reliable settings-window Dock behavior and reopen handling.
- Install flow split into `make cert` plus human-run `make allow`.

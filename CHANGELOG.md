# Release notes

## Unreleased

- What Claude knows about an app arrives when the app is touched. The notes on Notes, Notion, Safari, Terminal and TextEdit were all in the Mani skill, which a session had to load whole or did not have at all. Each is now a file in `skills/mani/app`, named after the bundle id, and the Mani bridge adds it to the first answer about that app (and to `guarda` when the app is in front), once every half hour at most. The skill is a quarter shorter.
- Read back what was typed. Inside `run_steps` the driver answers *Inserted N char(s)*, which says the text was sent, not that it is in the field; most batches that typed never looked. When a batch ends by typing and reads nothing back, the bridge now looks at the field (about 0.05 s when the text is there, half a second more when it is not) and says whether the text is there. It never types again by itself.
- Push to talk for noisy places. During a conversation hold Control, speak and release: Voce hears only what was said while the key was down, and from then on listens only that way. Two taps of Control go back to listening all the time, a single tap switches to push to talk, and *Ascolta solo con ⌃ premuto* in the menu does the same. The capsule says **Tieni ⌃ per parlare**. Control-C and other shortcuts change nothing. Switching voice off returns to continuous listening.
- Escape twice no longer leaves Mani off for good. It stopped them in every Claude session until someone used the menu, so later sessions without voice had no hands. They now come back with the next phrase or when voice is switched off. A block chosen in the menu stays until it is removed there.
- Mani no longer stop while you use the Mac. During a conversation a foreground gesture was refused if the mouse or keyboard had been used in the last two seconds. The bridge now looks at the window: in front, the gesture is delivered there; behind, it goes to the background and the answer says so. Nothing waits for you to stop.
- The rules for using the Mac reach every session. Which tool to choose (Mani or a browser automation), when to bring a window forward and what needs a confirmation are part of the Mani server instructions, no longer only of a skill that a session without voice might not load.
- Mani run in the driver's standard mode, with no list of allowed apps. The stop before a step that cannot be undone stays.
- Eyes without voice. The scene and the screen picture were the tool `voce_guarda` of the voice server, so a Claude session used without voice or dictation had hands and no eyes. They are now `guarda`, answered by the Mani bridge itself: one package for using the Mac, in any session. The voice server keeps the `[Scena …]` line on each phrase and no longer offers `voce_guarda`. Reconnect the MCP servers (`/mcp`) to see the new tool.
- Look before searching. When a name is not among the on-screen elements, the voice instructions and skill now say to read the screen image first (titles in thumbnails, text in pictures) and to search only if the image does not show it either.
- Scroll in Safari again. The window the driver listed was required to be exactly on top (`z_index` 0); with the capsule or a dialog above it the lookup failed and the capsule said *Scorrimento non verificato* while nothing moved. The topmost Safari window is used now and the reason of a failure goes to the service log.
- See the whole screen. `voce_guarda` with an image used to photograph only the front window through the Mani driver and often answered "Immagine non disponibile"; the menu bar, the Dock and the other windows were never visible. It now takes the full screen with `screencapture` and falls back to the front window only if that fails.
- Copy a dictation from the menu. *Appunti* puts *Copia l’ultimo dettato* one click away and lists the fifteen before it with their time; a click copies, and the last row opens the full list.
- Stay out of the way. With nothing going on the capsule shrinks to a dot, teal when dictation is ready, and opens for a conversation, a dictation, a caption, a message or the pointer. Dictation has its own colour, teal, where a conversation is orange.
- Keep the last dictations. The **Dettati** tab of the Voce window lists the last fifty, a click copies one and *Svuota* deletes them. They used to be gone when the app closed. They are stored in the user's Library on this Mac, readable by the user only, and still never reach the service log or a Claude session.
- Shorten the menu to the state and four actions; dictation, transcription, login, the capsule, the audio test, reconnecting and the version moved under *Impostazioni*.
- Keep dictation open with two taps. Tap Control twice, speak with your hands free, tap once more to finish; Escape discards. Holding the key still works as before. While it is open you can type and use shortcuts: only a lone tap of Control closes it.
- Say who transcribes each language. The menu rows used to read *Italiano*, *Automatica · più veloce*, *English*, with no word on which one stays on the Mac. Each now reads engine, place, language (*Parakeet · locale · automatico*, *ElevenLabs · cloud · italiano*), taken from the speech service, under a submenu called *Trascrizione*, and a line says that dictation always uses Parakeet on the Mac.
- Start dictating at once. The capsule used to show **Dettatura** and play its sound 0.3 s after the press, which felt like a wait even though recording had begun. Now the capsule answers the press itself and the sound follows after 0.1 s. The recorder is kept ready between dictations, with the microphone closed: first audio 0.13 s after the press instead of 0.17 s.
- Dictate anywhere, in Voce 0.6.0. With the app open and no conversation listening, hold left Control, speak and release: the words are written where the cursor is. Parakeet transcribes on the Mac (`/detta`, long speech in half-minute pieces cut at the quietest point); the text is not logged and reaches no Claude session. A tap, another key, another modifier or a mouse button while Control is down cancels, so Control-C and Control-Option-Space behave as always. The text is pasted through the clipboard and what was there returns 1.5 s later. Needs the Accessibility permission, asked once; until it is granted the capsule says so, because macOS hands out the key tap before the permission and then sends it nothing. Voce starts the speech service itself when no session has, and can open at login (*Apri Voce all’avvio del Mac*, on after the first launch).
- Starting Voce.app no longer opens a Claude session by itself. The switch, Control-Option-Space and *Nuova sessione di Claude a voce* do; before, the app could not stay open without starting one.
- Stop with Escape twice. During a conversation, two presses within a second silence the voice, drop the phrase being said, tell Claude to stop and switch Mani off until they are switched back on from the menu.
- Show what a command is acting on. When the first part of a phrase runs early, or the router presses something on screen, the capsule names it in orange (*▸ Apri YouTube*).
- Run a short command as the pause begins. *Apri YouTube* used to wait for the end-of-speech window and, with a fixed language, for the cloud transcription: about 1.6 s. The partial sent 60 ms into a pause now opens the app, site or existing tab if the whole phrase is that command; if the speaker goes on, the rest is handled as usual. Scrolling is left out: *Scorri* could still become *Scorri su*.
- Open what is already on screen instead of searching for it. *Apri GPT Live 1.2*, said with the video in the page, was searched on the web. When a phrase asks to open, press or go to something by name and the name is not a known app or site, the front window is read (0.2 s, no model) and its pressable elements are matched on whole words. One clear match is pressed at once by the router, without waiting for Claude; with several, or with a name one word off, the `[Scena …]` line carries up to four numbered candidates (`a schermo per «X»: 1) link «…»`) and Claude presses one or asks which; `a schermo niente` says a search is in order. Elements named like Send, Pay or Delete are never pressed by the router, the microphone page is never a target, and the switch that stops Mani stops this too. What is on screen stays out of the log on disk.
- Start on the first part of a phrase. *Apri YouTube e cerca…* used to wait for the end of the phrase and then for Claude. Now the first command runs as soon as a comma, *e* or *poi* followed by more words closes it, while the rest is still being said. Only fixed rules run early, and only what a later phrase can correct: opening an app, a site or a tab that is already open, and scrolling. Nothing runs early after *no*, *non* or *aspetta*, or when the phrase does not begin with the command. At the end the first part is not repeated: the rest goes to the fixed rules, the router or Claude, who is told what was already done. `"anticipo": false` in `config/config.json` turns it off.
- Reload the Mani bridge by itself. When `mani_mcp.py` changes on disk, the bridge restarts as the next call comes in, when no answer is owed, and hands the MCP handshake and that call to the new process: no `/mcp` needed after an update of Mani. A file with a syntax error does not replace the running one. The voice MCP still needs `/mcp`: it is always waiting inside a call and keeps the page server.
- Scroll by voice 8 times faster. Scrolling a page now sends a mouse-wheel event at a point of the page in the background (0.15 s) instead of bringing the window to the front first (1.3 s). In Safari it used a keyboard scroll that often did not move at all.
- Start faster. `voce_apri` now also waits for the first phrase and returns it, and the MCP instructions say the voice skill need not be loaded to start. Before, a start took three model turns in a row (load the skill, open, listen) before the first phrase was heard.
- Stop Mani before a step that cannot be undone. The rule *stop one step before sending, paying or deleting* lived only in the skill, while Mani can click in Spark and Messages. The bridge now refuses, before anything runs, a click on an element named like Send, Confirm, Pay, Sign, Publish or Delete (Italian and English), a menu item with such a name, Return in Messages, Command-Return in Spark and Command-Backspace in Finder. It learns element names from the window reads that pass through it; the call goes through with `"conferma_utente": true`, which the skill allows only after the user said yes to that step. A click by coordinates is not seen and stays under the written rule.
- Tell the skill that the user picks the tool: when they say to work with Mani, Safari or a browser automation tool, that one is used.
- Start a voice session from the menu at any time. *Nuova sessione di Claude a voce*, now right under the switch with **⌘N**, opens Claude Code in a fresh Terminal tab and moves voice there with the microphone on, even when another session holds it: that one is told and goes on in chat. Before, the item turned into *Mostra Voce* as soon as any session had voice. A right click on the capsule opens the same menu.
- Keep the talking session light. The voice skill used to tell Claude to do every job itself, in silence, so each result piled into the conversation: in one evening the session reached 440,000 tokens and an answer stalled for three minutes with six phrases waiting. Now one short thing is still done in place, but several requests in one breath, or a long job, go to one background helper each, on the smallest model that is enough, and only the outcome comes back: the helper's last step posts one bracketed line to the voice page, which wakes the listener. A bracketed line that starts with “[Dagli agenti” is a report, never the user's words or an order.
- Speak a little faster. The ElevenLabs voice goes from speed 1.15 to 1.2, the most the API accepts; `elevenlabs_speed` in `config/config.json` sets another value between 0.7 and 1.2.
- Do not lose a short answer. ElevenLabs sometimes returns nothing for a one-word phrase such as *“sì”* or *“no”*, and the phrase vanished. The voice detector has already heard speech, so an empty answer now goes to Parakeet instead.

## 0.5.2 · 17 December 2026

- Choose the language from the menu. **Lingua** offers *Italiano*, *Automatica · più veloce* and *English*, and the choice survives a restart. Automatic is Parakeet alone, about 0.1 s a phrase, which detects the language by itself and cannot be forced to one: on very short Italian phrases it sometimes hears English. A fixed language uses one engine that accepts it, about half a second: Whisper on the Mac or, with `trascrizione`, ElevenLabs, OpenAI, Groq or any OpenAI-compatible service. Every phrase is transcribed by one engine only. Parakeet keeps writing the words in the capsule and takes over when the chosen engine does not answer.
- Measured on 54 short synthetic Italian phrases: ElevenLabs with Italian fixed and the `parole` vocabulary 40 right, Parakeet 26, Whisper on the Mac 24. Pushing Parakeet towards Italian with a word boost did not help and, stronger, made it invent sentences.
- `"seconda_lettura": false` turns off the Whisper second reading of short phrases in Automatic. `"parakeet": false` skips Parakeet and MLX, for example on an Intel Mac.
- Stop the second reading from spoiling a phrase Parakeet had right: a single letter or an English word from Whisper no longer replaces it (*“No”* had become “e”, *“Vai”* “Bye”).

## 0.5.1 · 17 December 2026

- Move voice from port 8770 to 18770. 8770 is Apple's registered photo-sharing port: `sharingd`, the macOS daemon behind AirDrop and Sharing, started listening on it in the middle of a working day and `voce_apri` could no longer open voice in any session. The app, the speech service, the router and the Safari page all use the new port, and the error now says how to see which program holds it. Claude sessions opened before this version need one `/mcp` reconnect.
- Understand short phrases. Parakeet chooses the language by itself and on a phrase of one or two seconds it often chose English: *“Fai il login”* arrived as “File login”, *“Sì”* as “See”, *“Entra con SPID”* as “Entra go speed”. Phrases up to four seconds are now read a second time by Whisper with the language fixed to Italian, kept loaded in a local service so it costs half a second instead of two. Parakeet still decides whether anything was said at all, so noise does not become an invented phrase. `parole` in `config/config.json` lists the names and acronyms you use.
- Stop the fast router from swallowing phrases it did not understand. Asked about a garbled phrase, the model answered “open the app that is already in front” with high confidence: nothing visible happened and Claude never received the phrase, so the same request was repeated in vain. An app now counts only if the phrase names it or starts like a command, and the app already in front only if it is named.
- Tell Claude what the router did on its own. A phrase executed on the Mac without Claude now appears on the next one as `[Eseguite sul Mac senza passare da te: …]`, so Claude keeps the thread and can repair a wrong guess.
- Drop sounds that are not phrases. “Mm”, “ehm” and the like no longer interrupt Claude or reach it.
- Teach the voice skill to read a garbled phrase by ear and with the scene, to act on the likely reading when the action can be undone, to look before asking “which one?”, and never to ask the user to repeat twice or to speak more slowly.
- Teach the Mani skill to work a logged-in website in Safari, from a real portal: open the tab without taking focus, leave the login to the user, read narrowly, act by role and name, wait on text that only the new page has, stop before every irreversible step. The method lives in `skills/mani/references/siti-web.md` and is read only for website work, so everyday commands do not load it.
- State one rule for foreground and background: during a voice conversation the window or tab being worked on comes to the front at once; when Mani works on its own from a typed session everything stays in the background, with the pointer and focus left alone. The skill lists what works in the background and what moves the real pointer.
- Click coordinates are pixels of the screenshot just returned. An older note in the skill said otherwise.
- `scripts/version.py` accepts an installed app that is behind `main` only by commits that do not touch the app sources, so a change to a skill or to documentation no longer reports a mismatch.

## 0.5.0 · 17 December 2026

- Keep macOS permissions across updates. `scripts/signing-identity.sh` creates a local code-signing identity once per Mac and builds use it. An ad-hoc signature made every update a new app, so macOS asked for the microphone again each time.
- Switch audio devices in about a second. Going from the Mac speakers to AirPods took twenty-five seconds: Voce retried an echo cancellation the headset refuses and noticed a silent input only after four seconds. It now remembers the refusal, detects a stalled input in a second and a half, shows **Cambio audio…** with the new device name, and starts the interrupted answer again on the new device.
- Do not lose answers. One that arrives while someone is talking waits for the next pause. Click the bars to silence Voce while it speaks.
- Keep the microphone on when voice moves to another Claude session, and stop opening a new session when one is already open: Voce waits for «voce» there. *Apri una sessione nuova di Claude* in the menu starts a fresh one.
- Separate Mani from the voice switch. Switching voice off also blocked Mac control in every Claude session, including ones used only by typing. The capsule switch now governs voice alone. Mani has its own emergency stop, *Mani: controllo del Mac*, in the menu.
- Name the cause of a problem on the capsule and report it once in the conversation instead of at every retry.
- Start voice in any Claude session, including one already at work. `voce_apri` takes the voice over from the session that holds it instead of failing on the busy port, and `voce_chiudi` releases it. The session that loses it is told so and continues in chat. A session still running an earlier version cannot hand over: close it once.
- Give Claude eyes. Every phrase now arrives with the scene on screen at that moment: frontmost app, window, Safari tab, focused element, selected text and visible windows, captured in about 0.15 seconds. Claude starts from it instead of looking first, and understands “this” and “here”. The new `voce_guarda` tool checks the screen before an outcome is reported, optionally with an image of the front window. Restart the voice session to load it.
- Run short compound commands on the fast path. *“Porta Safari in primo piano e apri YouTube”* used to go to Claude and took about twenty seconds. The router now splits two or three short commands, decides them in parallel in about 0.4 seconds and runs them in order. If one part is uncertain nothing runs and Claude gets the whole phrase.

## 0.4.0 · 17 December 2026

- One switch, always in the capsule. In this version it also blocked Mani; 0.5.0 separates the two. Control + Option + Space and the menu flip the same switch.
- See that Voce hears you. The bars follow the real microphone signal whenever it is open, and the words it understood appear in the capsule while you speak. A dead input shows as **Non ti sento** instead of looking like patient listening.
- Stay out of calls. When another app captures the microphone Voce pauses and resumes when the call ends. *Ascolta comunque* in the menu overrides it for that call.
- Keep Mani connected. A bridge in front of the driver restarts the daemon on the next request after a stop or the 24-hour limit, instead of leaving every session disconnected. Sessions opened before this version need one `/mcp` reconnect.

## 0.3.5 · 17 December 2026

- Follow the Mac's audio devices like a call app. Connect or remove AirPods, or pick another microphone or speaker, and Voce moves to the new default within about a second without a click.

## 0.3.4 · 17 December 2026

- Open the microphone during a call and with Bluetooth headsets. When echo cancellation is refused or delivers no audio, Voce falls back to plain input, and it builds a fresh audio engine after every device change.
- Write a technical audio trace to `~/Library/Caches/com.lemons.voce/audio.log`: formats, device changes and error codes, never speech or text.

## 0.3.3 · 17 December 2026

- Keep listening when AirPods or another audio device connects. macOS stops the audio engine on a device change; Voce now reopens the microphone on the new device and follows its sample rate. The no-signal check allows one recovery per incident instead of one per session.

## 0.3.2 · 17 December 2026

- Hear the built-in microphone again. With echo cancellation on, a MacBook microphone arrives as nine channels and the conversion to mono produced silence, so Voce showed "In ascolto" without ever detecting speech. Voce now reads the processed first channel.

## 0.3.1 · 17 December 2026

- Recognize a new Terminal tab even when macOS gives it another window ID. Check that the selected terminal device is new and idle before starting Claude.
- Honor an explicit microphone start after a session change. Preserve a pause during startup. Distinguish a failed tab launch from a slow Claude startup.
- Report a failed Parakeet load. Calling `voce_apri` retries the model inside its existing service.
- Avoid replaying an entire command when a later step raises an exception.
- Keep the router and local rules fixed for the lifetime of the speech process. Use `python3 scripts/version.py --services` to check loaded code. Releases now check both skill links and MCP registrations before installing, and record a digest of the installed executable.

## 0.3.0 · 17 December 2026

- Launch Claude in a verified new Terminal tab and start listening when services are ready.
- Capture, play and interrupt audio natively without opening a browser or transcript window. The desktop detector uses an adaptive amplitude threshold. Safari retains Silero.
- Recognize greetings as microphone checks. Provide a playback test and show delayed requests.
- Use one source checkout for the app, both MCP integrations and both skills. Show the installed Git revision and verify the release against GitHub.

## 0.2.0 · 17 December 2026

- [Voce for macOS](docs/MAC.md) adds a draggable microphone capsule, live input levels, a transcript window and a global Control + Option + Space shortcut.
- Explicit pause stops microphone tracks. Reconnect honors that choice. WebKit media permission is limited to microphone access by the local main frame.
- Connection checks run asynchronously. The menu shows when Claude Code or Parakeet is unavailable.
- The Voce MCP can open the installed desktop client and fall back to Safari.
- Local builds include a custom icon and a visible version number.

## 0.1.0 · 17 December 2026

- Added the original menu bar shell and Claude Code launcher to version control.
- Added per-user MCP setup, connection checks, offline tests and latency reports.
- Separated ready and unfinished routing decisions and added a direct path to Claude for conversation.

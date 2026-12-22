# Voce for macOS

<img src="voce.png" alt="Voce app icon" width="88">

Voce is the menu bar companion for Deus ex Machina. It shares the voice service, speech recognizer and Claude Code session with the browser interface. A small floating panel, the capsule, comes while there is something to show, whatever app is in front, and goes when it is over. You can drag it elsewhere or do without it.

<img src="capsule.png" alt="The capsule in a conversation: listening, a live caption, Claude working, Claude speaking, push to talk, following you, a change of audio device. And the rest: dictation, a pause during a call, Claude not listening, a session to open, no microphone signal, no microphone" width="760">

## Build and install

Use an Apple Silicon Mac with the Command Line Tools for Xcode, Python 3.11+ and Node. Complete [MCP setup](SETUP.md) in a single checkout, then run these commands from its root.

```bash
git status -sb
git fetch origin
git merge --ff-only origin/main
scripts/release-mac.sh
python3 scripts/version.py
```

Run `scripts/signing-identity.sh` once per Mac before the first install. It creates a local code-signing identity in your login keychain so that macOS keeps Voce's microphone and automation permissions across updates. Without it every build is signed ad hoc and macOS asks again each time.

The installer accepts only a clean main branch that matches GitHub. It builds and signs locally, saves the previous bundle as `Voce.app.rollback` under ~/Archivio and records the executable’s SHA-256 digest in the local Git directory. The version check flags a replaced executable even if the embedded commit is unchanged. Earlier installations have no receipt. A new local signature may trigger a macOS permission prompt. Quit and reopen Voce after installing. In the Claude Code sessions already open, reconnect *voce* and *mani* from `/mcp` to load the new code. Team members run the update separately on their Macs.

## First conversation

1. Open **Voce.app**. A running voice server is reused. With none, Voce waits and offers dictation (see below): it no longer opens a session by being started. Choose *Accendi Voce* in the menu, press **Control + Option + Space** or choose *Nuova sessione di Claude a voce*, and Voce requests a fresh tab in the current Terminal window and starts Claude Code there, with Sonnet at medium effort. If there is no Terminal window it opens one. The launcher checks the new tab before running a command. It uses the running Cua Driver, or System Events if the driver is unavailable. macOS may require Automation or Accessibility permission.
2. Allow microphone access when prompted. Listening starts automatically once the local services are available. The chat window can stay closed.
3. Speak in Italian. The capsule shows microphone activity in orange and Claude speaking in purple. Click the conversation bubble for the transcript or use **Prova audio** to test speech playback.
4. Use the menu or **Control + Option + Space** to turn voice on and off; while it is on, the switch in the capsule does the same. Off stops listening and speech at once. Closing the transcript leaves the switch unchanged. After a fresh launch Voce listens at once if a session already has voice. Mani does not depend on it: a Claude session can work on the Mac with voice off. *Mani: controllo del Mac* in the menu is its own emergency stop. Unticked, the Mani bridge refuses every action in every session until you tick it again, and no session is disconnected.
5. The bars follow the real microphone signal whenever it is open, fainter until speech is detected. The words Voce understood appear in the capsule while you speak. **Non ti sento** means buffers arrive but every sample is zero: check the input device.
6. *Impostazioni › Trascrizione* in the menu chooses who transcribes the conversation. Each row reads engine, place, language: *Parakeet · locale · automatico*, *ElevenLabs · cloud · italiano*, *ElevenLabs · cloud · inglese*. Dictation always uses Parakeet on the Mac. A fixed language waits about half a second for an engine that accepts it; Automatic is Parakeet alone in a tenth of a second. See [the language table](SETUP.md#choose-the-language-and-who-transcribes).
7. When another app captures the microphone, Voce assumes a call and pauses (**Pausa · in call**). It resumes when the call ends. Choose *Ascolta comunque* from the menu to listen during that call. macOS speech services are ignored. This needs macOS 14 or later.
8. Connect or remove AirPods at any time: Voce follows the Mac's default microphone and speaker in about a second, shows **Cambio audio…** and the new device name, and starts the interrupted answer again on the new device.
9. An answer that arrives while someone is talking waits for the next pause, up to about fifteen seconds; after that it is only written in the transcript, as *Claude (non detta)*. Click the bars to silence Voce while it speaks.
10. Voice is not tied to the session Voce opened. Say or type «voce» in any Claude Code session, including one already at work, and it moves there with the microphone still on, also when the window that had it has been closed. With a session already open Voce waits for that instead of opening another one. *Nuova sessione di Claude a voce* (**⌘N** in the menu, also with a right click on the capsule) always opens Claude Code in a fresh Terminal tab and moves voice there, even when another session holds it.
11. The capsule says whose turn it is: **In ascolto** in orange, yours; **Claude lavora** in purple, Claude's. After twenty seconds of silence the session goes idle in the terminal and keeps listening in the background: you can type in it, and speaking wakes it up. **Claude non ascolta** means the session ended its turn without listening, for example after Escape: write *voce* in its window. *Sessione* in the menu names the session with the voice, says for how long it has been working, and on which phrase if you said it, and lists the other sessions that opened voice before and are still waiting for it in the background: one click moves the voice there. The waiting in the background needs Claude Code 2.1.304 or later.
12. Say *guarda lo schermo* or *guarda qui* and Claude receives the picture of the screen as it was while you were speaking. Say *seguimi* and it watches step by step what you do, with a picture after each step, and speaks only when it helps; *basta* ends it. Needs the Screen Recording permission for the terminal that runs Claude Code.
13. Correct Claude while it works on the Mac: just say it. The next click or keystroke of Mani is held back until Claude has read your words. A gesture already sent is not undone, and a command given without Mani, such as a script, is not held back. Claude is also told to act in the app in front of you unless you clearly name another one.

## Capsule and menu

With nothing going on there is no capsule. It comes at the top of the screen for a conversation and stays until voice is off; for a dictation, while the key is held or dictation is left open, and goes the moment you let go, without waiting for the last words to be written; for a message, as long as it takes to read. A missing permission stays until it is granted. Conversation is orange, Claude speaking purple, dictation teal. Untick *Impostazioni › Mostra la capsula quando serve* never to see it.

The menu shows the state, the session that has the voice, then *Accendi / Spegni Voce*, *Nuova sessione di Claude a voce*, *Chiama dal telefono…* ([from an iPhone](PHONE.md)), *Mani: controllo del Mac*, *Conversazione e dettati* and **Appunti**: *Copia l’ultimo dettato* on top, then the last fifteen dictations with their time, one click to copy any of them, and the full list in the window. What is set once lives under **Impostazioni**: dictation, transcription, opening at login, the capsule, how long the [app on the iPhone](PHONE.md#the-app) is good for, the audio test, reconnecting, the shortcut and the installed version.

## Dictation without a session

Voce can stay open all day (*Apri Voce all’avvio del Mac* in the menu, on after the first launch of 0.6). While no conversation is listening, hold **left Control**, speak, release: the words are written where the cursor is, in any app, while you speak. Or tap Control twice, speak for as long as you like with your hands free, and tap it once more to finish; the capsule shows **Dettatura · ⌃ per finire**, Escape throws the dictation away, and a dictation left open is written after 280 s.

Go anywhere while you speak: click, scroll, change page, tab or app. Nothing you do ends the dictation, except Escape. The words are in the field where you began for as long as you are there. When you go to another one they are taken back, the capsule shows what you are saying, and when you let go the whole text is written **in the field where you are then**. In a few cases, listed in point 3, the first words also stay where they were.

1. Transcription is local: Parakeet, through the `/detta` address of the same speech service. The text is not written to the service log and reaches no Claude session. If no session has started the service, Voce starts it. The last fifty dictations are kept on this Mac, in `~/Library/Application Support/com.lemons.voce/dettati.json`, readable by you only: the **Dettati** tab of the Voce window lists them, a click copies one, *Svuota* deletes them all.
2. Recording and the capsule (**Dettatura**) begin with the press, and the capsule goes with the release; a short sound follows the press a tenth of a second later. The microphone delivers its first audio about 0.13 s after the press, the time the hardware takes to open: Voce keeps it closed between dictations. A tap shorter than 0.3 s cancels, and so do another key, another modifier or a mouse button right after the press (before the first word, within a second): Control-C, Control-click and Control-Option-Space behave as always, and a quick one does not beep. From then on the Control you are holding is not part of what the mouse does: a click is an ordinary click, not the menu of Control-click, and scrolling is ordinary scrolling. The same goes for Return and for the shortcuts with Command, such as Command-Tab and Command-V. The others with Control, such as Control-Tab and Control-C, still do what they say. The dictation goes on through all of them, and with the new microphone if you plug in or choose another; if none answers for three seconds, what you have said is written.
3. The words appear about a third of a second after you say them and are corrected as the sentence goes on; the release reads the last half minute once more as a whole and fixes the rest. Voce types only where text is written (a text field, a rich editor, the terminal). Elsewhere, or with *Impostazioni › Scrivi mentre parlo* unticked, the words show in the capsule and the text is pasted at the end.

   **When you leave a field** the words are taken back a moment before your click or shortcut reaches another app, window, tab, page or field. A link and a row of a list count as leaving: another note, another conversation. A button in the same window does not: it may be the one that sends the message, it finds the words there, and what it has sent is not written again elsewhere. The first words also stay where they were, and the whole text is written where you let go all the same, when taking them back would not be safe or Voce cannot know that you are going: a field in which you have meanwhile clicked, pasted or selected something, because the cursor may have moved; a web page that does not let its text be read; a window chosen from a menu; another desktop reached with a gesture.

   **What you do in a field** is yours. Something you select while you speak is not typed over: the words wait in the capsule, and when you let go they continue next to it, or take its place if none of them were in that field, as anything pasted would. A web page that does not let its text be read does not say what is selected either: after a click in it the words wait for the release and go where the cursor is. A key you type closes what is written before it: a prompt sent with Return is not written again elsewhere, and with Tab you can fill a form box by box (after two taps: with Control held it is Control-Tab).

   **When you let go** what has been understood so far is written at once, and the last reading corrects it. If you have already gone on by then, nothing is added or erased, and if the last words were still missing the capsule says that the whole text is under **Appunti**. If a button, or a click on an empty part of the page, has taken the keyboard away from the field, the words go on there as long as you are in the same window and the field lets its text be read. If no field takes text where you let go, the text is pasted, and when some of it had been written before, the capsule says that it is under **Appunti** too. Only where a gesture has taken you nothing is pasted: the words are where you left them. A phrase of which nothing had been understood yet, like a text pasted at the end, goes where the cursor is when it is ready.
4. A pasted text goes through the clipboard with Command-V. What was on the clipboard returns 1.5 s later, unless you copied something else meanwhile. The entry is marked transient for clipboard managers. In a protected field (a password) nothing is pasted and the text stays on the clipboard.
5. macOS asks once for **Accessibility** (System Settings › Privacy & Security). Voce needs it to notice the key and to write. Until it is granted the capsule says so.
6. *Impostazioni › Dettatura · tieni ⌃ o due tocchi* switches it off. Another key: `defaults write com.lemons.voce dictationKey rightOption` (also `rightControl`, `leftOption`, `rightCommand`, `leftCommand`, `fn`, `none`), then reopen Voce.

During a conversation the same permission gives **Escape twice** within a second: the voice stops, the phrase being said is dropped and Mani are stopped at once in every session. Claude finds *Fermati* (“stop”) among the phrases to read, as soon as it looks there: a command it has already started is not cut off, and Escape in its window does that. Mani come back with your next phrase or when you switch voice off. *Mani: controllo del Mac* in the menu is the lasting block: only you remove it.

## Push to talk

In a noisy place Voce would keep hearing the room. The dictation key does the same job during a conversation:

1. Hold **Control**, speak, release. Only what was said while the key was down is heard, and it is sent at the release without waiting for silence. You can click and change window meanwhile, as in a dictation. From then on Voce listens only while the key is held; the capsule says **Tieni ⌃ per parlare**. If Claude is speaking, holding the key interrupts.
2. Tap Control **twice** to go back to listening all the time. A single tap switches to push to talk without saying anything.
3. *Ascolta solo con ⌃ premuto* in the menu shows the current mode and changes it. Control-C, Control-click and Control-Option-Space do not.
4. The choice lasts through a change of microphone or session, and ends when voice is switched off. It needs the same Accessibility permission as dictation, and Voce.app: the Safari page always listens.

## Recovery

- **In attesa di Claude Code** — Check that Claude Code is running and that the Voce MCP server is connected. Choose *Nuova sessione di Claude a voce* from the menu to try again.
- **Errore Parakeet** — The model failed to load. Ask Claude to call `voce_apri` again. The service retries the failed model load once per request.
- **Parakeet…** — The speech service is unavailable or still loading. Ask Claude to call `voce_apri` again to start the service if it is down.
- **Microfono non disponibile** — Every attempt to open the input failed. `~/Library/Caches/com.lemons.voce/audio.log` lists the formats, device changes and error codes, never speech or text.
- **Dettatura: consenti Voce…** — Add Voce under System Settings › Privacy & Security › Accessibility. Dictation and Escape twice start as soon as it is granted. If Voce is already listed and switched on but the capsule keeps asking, the entry belongs to an older build: run `tccutil reset Accessibility com.lemons.voce`, reopen Voce and switch it on again.
- **Parakeet non risponde** (dictation) — The speech service is down or still loading. Voce restarts it within half a minute; `data/voce_stt.log` says why it stopped.
- **Riconnetti** — Restarts the audio connection. The app preserves a deliberate pause. System sleep, or a change of Claude session that you did not ask for, switches listening off.
- **Esci da Voce** — Quits the client. Claude Code and its services have their own lifecycle.

## What runs where

Swift owns the menu, capsule, transcript, AVAudioEngine capture and playback. The Mac client uses a local adaptive audio threshold, keeps the start of each phrase and converts input to mono 16 kHz. Short commands use 340 ms of silence, longer speech 460 ms and Notes dictation up to 1.1 seconds. ElevenLabs PCM is streamed at 24 kHz. A failed stream can fall back to whole-response playback.

Parakeet, the router and Claude Code use the same local APIs as the Safari fallback. Safari retains Silero and the Web Audio implementation. The desktop client does not depend on WebKit. See the [privacy notes](SETUP.md#privacy-and-permissions). The local status file in ~/Library/Caches/com.lemons.voce contains no audio or transcripts.

## Contributors

Read [AGENTS.md](../AGENTS.md) for the release workflow. The app menu reports the installed commit. Use scripts/build-mac.sh for local testing only. The installer will reject changed source files, a mismatched release tip or a different remote.

# Call your Mac from the phone

Tap **Chiama il Mac** on your iPhone and you are in the same conversation you would have sitting in front of it: you speak into the phone and Claude's answer comes out of the phone. At home or outside, over your own [Tailscale](https://tailscale.com) network, with no audio driver on the Mac and no service in between. There are two ways, and the Mac answers both in the same manner:

| | The app | The page in Safari |
|---|---|---|
| To have it | Xcode on the Mac and an Apple account; a free one is enough, and Voce [renews the app by itself](#the-app) | Nothing |
| Phone locked, or another app in front | The call goes on: to iOS it is a phone call | The voice may stop |
| The Mac's screen | **Vedi il Mac** opens [Sill](https://github.com/Saffsanity/sill), a separate app that also lets you touch and type; the voice goes on behind it | On the page, sharp enough to read, to look at only |
| A locked Mac | One tap and Face ID [unlock it](#unlocking-the-mac-with-face-id) | It stays locked |
| One tap away | Its icon, the Action button, Siri | A bookmark |

> **Status.** The app has been used on an iPhone with iOS 27, on Wi-Fi and on the cellular network: pairing, speaking over Claude, *Muto* with the button, the locked phone, a locked Mac opened with Face ID (also with its display off) and locked again by hanging up, a new session opened from the phone, the Mac's screen in Sill on the cellular network with the call going on behind it, and a change of network in the middle of a call, after which the line came back by itself in five seconds. With nobody speaking, the microphone heard the phone's own voice at about −90 dB, so Claude never mistook it for yours. Still tried on a Mac only, with simulated phones: the page in Safari, street noise, Siri or an alarm during a call. Earphones have not been tried: see [what to look at](#if-something-sounds-wrong).

## What you need

1. Tailscale on the Mac and on the phone, signed in with the **same account**, and *HTTPS Certificates* switched on for your network (login.tailscale.com › DNS). iOS gives the microphone only to an HTTPS page, and the app accepts nothing less.
2. For the app, iOS 18 or later. For the page, iOS 16.4 or later; 27.2 or later is better, because some earlier versions crackle when a page uses echo cancellation ([WebKit bug 326286](https://bugs.webkit.org/show_bug.cgi?id=326286)).
3. macOS 13 or later to see the screen on the page; with macOS 12 the page is voice only.

## The app

It is small, it is in [`ios`](../ios), and you build it yourself: there is no copy to download.

1. Install Xcode from the App Store and open it once. The iOS platform it offers to download, 9 GB, is only the simulator: you can do without. In *Settings › Apple Accounts* sign in with your Apple account, and open the account there so that Xcode reads its team.
2. Connect the iPhone with a cable, unlock it and tap *Trust*. Switch on *Developer Mode* on it (*Settings › Privacy & Security*): it restarts.
3. Run `scripts/release-iphone.sh`. The first time, iOS does not open the app until you trust its developer, which is you: *Settings › General › VPN & Device Management*, then your Apple account, with the phone online.

There is no need to choose a team in the project: the script passes yours, and nothing of it ends up in the repository. If Apple says that the app's identifier belongs to somebody else, take one of your own and always use the same: `BUNDLE=com.example.voce scripts/release-iphone.sh`.

With a free account iOS opens an app for seven days, then wants a new permit from Apple. **Voce gets it by itself**, once a day: when the phone is on the same Wi-Fi as the Mac, or on a cable, the Mac is unlocked and nobody is speaking. It takes about ten seconds; the phone can stay locked, and the app is not touched, unless Apple has meanwhile changed the certificate that signs it: then it is installed again, with everything in it still there. *Impostazioni › App del telefono* in the menu says how long it is good for, and a click renews it at once. The capsule speaks up when Apple wants you to sign in again, in *Xcode › Settings › Apple Accounts*, and in the last two days, when it says what is in the way. The Mac that put the app on the phone is the one that renews it: let one Mac do it. Away from it for a week, the app stops opening until you are back: nothing is lost, and the page in Safari still works. What Xcode answered last is in `data/release-iphone.log`.

To put a new version of the app on the phone run the script again: the pairing and the permissions stay. A paid Apple account makes the seven days a year.

## Pair the phone, once

1. On the Mac choose **Chiama dal telefono…** from the Voce menu. The first time macOS asks to let Voce record the screen, for the page in Safari: allow it, reopen Voce and choose the item again. Without it you can still talk.
2. Turn Tailscale on in the phone. Open the app and point it at the code, or use the phone's camera for the page. The code is good for three minutes and once: app and page are paired separately. *VPN On Demand* in the Tailscale app keeps it on by itself, so that a call is one tap.
3. Tap **Chiama il Mac** and allow the microphone. If you use the page, add it to your bookmarks.

The first time, Tailscale requests an HTTPS certificate for this Mac. Certificates are listed in public logs, so **the Mac's name in your Tailscale network becomes public** and stays there. Only the name: the page cannot be reached from outside your network. If the name says too much, change it in Tailscale before pairing.

## During a call

| | |
|---|---|
| Speak, or speak over Claude | As in front of the Mac: a phrase ends with a short silence, and your voice stops the answer. |
| **Muto** | The microphone sends nothing. **Tieni premuto e parla** appears: only what you say while holding it is heard. Good for noisy places. The app keeps this mute to itself, so iOS's own panel does not show it. The one in the panel works too. |
| Two soft notes now and then (app) | Claude is working, or the Mac is opening a session: the line is fine. They stop when it speaks or listens. A Claude session opened before Voce was updated does not say when it works: reconnect *voce* from its `/mcp`, or open a new one. |
| **Vedi il Mac** (app) | Opens Sill, which has its own app on the Mac and its own pairing: a phone paired with it holds the Mac's keyboard and pointer. The way back is the call at the top of the phone's screen. Away from home it needs *Remote access* in Sill's settings on the Mac. There, leave *Lock this Mac when the last device leaves* off: Sill knows nothing of the call and would lock the Mac as you go back to it. Voce does it in its place, [and not during a call](#unlocking-the-mac-with-face-id). |
| **Sblocca il Mac** (app) | Appears when the Mac is locked: [see below](#unlocking-the-mac-with-face-id). |
| **Schermo** (page) | Shows or hides the Mac's screen. Hidden, it uses no data. Pinch or tap twice to enlarge: the Mac sends more detail for the part you are reading. Turn the phone sideways for the whole width. |
| **Apri una nuova sessione di Claude** | Appears when nobody is going to answer: no session has voice, or the one that has it ended its turn without listening. Not while Claude is working. |
| **Riaggancia** | Ends the call, and so does closing the app or the page. *Riaggancia il telefono* in the menu and the switch of the capsule do the same from the Mac. |

The Mac's own microphone is closed during a call and stays off afterwards, also when a conversation was going on in front of the Mac: hanging up ends it. The Claude session keeps waiting at no cost, and the next call goes on with it. If no session has voice when you call, Voce opens one.

## What to expect when…

| | |
|---|---|
| the phone is locked or you change app | With the app nothing changes: the call is at the top of the screen and on the lock screen, with its own mute and hang-up. In a normal Safari tab the voice should go on; the picture stops and comes back with the page. A page added to the Home Screen may lose the microphone: use the bookmark. |
| the line drops | The call is kept for a minute. When the phone is back, Claude takes up the answer from the sentence it was saying, and says what it had ready meanwhile. |
| the Mac hangs up while the phone has no line | The call is over. A phone never starts one by itself: it takes a tap. |
| somebody calls you, or Siri or an alarm takes the microphone | In the app, answering a real call ends this one; after Siri or an alarm it goes on. The page says that the microphone is taken and starts again by itself; if it does not, touch the screen. |
| there is steady noise around | Voce learns the level of the last seconds and listens above it. A lone cough or a slammed door may pause the answer for a second; it goes on by itself. |
| the Mac is locked, as it usually is when you are away | You can talk with Claude, who can work with files, commands and services but not with the apps. The app can unlock it with Face ID; the page shows the lock screen and leaves it as it is. If no session has voice, the new one opens in a Terminal window of its own, because a locked Mac takes no keystrokes for a tab. |
| the Mac is asleep | It cannot be called. With a paired phone Voce keeps it awake while it is **plugged in**, with the display off (*Impostazioni › Resta sveglio per il telefono*). On battery, or with the lid closed, it sleeps. |

## Who can call

Whoever talks to Claude Code on your Mac can make it act, so there are three locks, all needed:

1. **Your network.** Voce listens on `127.0.0.1:18772` and opens nothing on the router. `tailscale serve` is the only way in, runs only while Voce does and leaves nothing in Tailscale's settings. That port cannot be published by Tailscale Funnel.
2. **Your account.** Tailscale says who is calling and overwrites any claim made by the caller. Only the account that owns the Mac gets an answer, not other people in the same network.
3. **Your phone.** The code on the Mac's screen gives the phone a secret. The page itself cannot read it, and the app keeps it in the keychain of that phone, out of iCloud. The Mac keeps only its fingerprint. Requests from other sites open in the same browser are refused. Safari, though, sends the page's secret to anything else published over HTTPS under the same name of the Mac, whatever its port: do not put there what you do not trust.

*Dimentica i telefoni abbinati* closes the way in and makes every phone start again from the code: in the app, *Dimentica il Mac* and then the new code. Whoever holds your unlocked phone can call the Mac: use it if you lose one.

Sound and picture travel between the two devices and nowhere else, inside Tailscale's encryption. What you say is then transcribed and answered exactly as in front of the Mac, with the same services ([privacy notes](SETUP.md#privacy-and-permissions)). `audio.log` receives figures every few seconds (loudness, lost audio, pictures drawn), never words or sound.

## Unlocking the Mac with Face ID

In the app only. When you call a locked Mac, **Sblocca il Mac** appears. The first time it asks for the Mac's password; from then on a tap and your face are enough, and the Mac unlocks by itself.

- **In the phone.** The password is in the keychain of that phone, which gives it only after Face ID or Touch ID. It is not in iCloud and not in backups. iOS throws it away when a face or a finger is added or the passcode is removed, and *Dimentica il Mac* deletes it.
- **On the way.** It goes on the line of the call, inside Tailscale's encryption and HTTPS. On the Mac, `tailscale serve` hands it to Voce over `127.0.0.1`.
- **On the Mac.** Voce types it at macOS's lock screen and presses Return. Before each key it checks that the Mac is locked and that the keys go to the lock screen's own password field: they cannot end up in an app. The password is not stored and not logged. After five wrong ones the phone cannot try again until the Mac has been opened by hand.
- **Afterwards.** A Mac opened by the phone is locked again when the call ends, because you may not be there. One used from away through Sill is locked half a minute after you leave it, or when you hang up: never during a call. *Impostazioni › Blocca il Mac quando lascio Sill da fuori casa* turns this second lock off.

Claude cannot do this by itself: it takes a tap and your face. Once the Mac is open, though, Claude can use its apps, as when you are sitting there. It is not Touch ID: it does not answer passkeys or requests for an administrator's password. After a restart the first login has to be made at the Mac. Voce needs the *Accessibility* permission, the same as for dictation.

## If something sounds wrong

`~/Library/Caches/com.lemons.voce/audio.log` has a line like this for every few seconds of call:

```text
phone echo=-52/-38 quiet=-61/-44 lost=12 hz=48000 frames=140 kb=410 behind=0 visible=1
```

- `echo`: how loud the microphone was while Claude spoke, average and peak in dB. Near `quiet` the phone is cancelling its own voice well. If it is 20 dB above, Voce may interrupt itself: it goes on by itself and after the first time turns that echo down. Lower the volume, or use earphones.
- `lost`: milliseconds of microphone that never arrived. More than a few hundred cut words.
- `frames`, `kb`, `behind`: pictures drawn, their weight, how many wait to be drawn.

**Il Mac non risponde** — Tailscale is off on one of the two, the Mac is asleep, or Voce is closed. **Non trovo Tailscale / certificati HTTPS spenti** — the panel says which step is missing. **Un altro programma usa la porta** — quit the other program, or a second copy of Voce.

## For contributors

`scripts/test-mac.sh` checks who may come in, the messages, the sound code of page and app and the flow of pictures, in a few seconds and without permissions. `tests/phone-call.sh` runs whole calls on the Mac alone, silently: the page in a Chromium browser and in WebKit, or phones made of code with their own troubles (`ENGINES="drop echo-20 street"`, see `tests/phone-virtual.js`). `ENGINES="app-drop app-street"` does the same with the line, the call and the sound of the iPhone app, which are plain Swift and run on the Mac (`tests/ios/main.swift`); microphone, system call and screens need a real iPhone. It never reaches the real services that can act on the Mac.

Page and app speak to the Mac over WebSockets. The page has two, so that a heavy picture never holds up a word; the app only the first:

| Line | Phone → Mac | Mac → phone |
|---|---|---|
| `/voce`, `/voce/<call>` | 40 ms of 16 kHz, 16-bit sound after four bytes (kind, whether a reply is playing); only the four bytes when muted. The Mac's password after four bytes of another kind. JSON: `finito`, `muto`, `premi`, `lascia`, `nuova`, `misure`, `riaggancia` | 24 kHz sound after eight bytes (kind, reply number). JSON: `chiamata`, `stato`, `riga`, `parziale`, `fine`, `basta`, `eco`, `vivo`, `mac` (locked or not), `chiusa` |
| `/schermo/<call>` | the number of each picture as it arrives; JSON: `vista` (width wanted), `intero` | H.264 with start codes after twelve bytes (kind, whole or not, number, time). JSON: `formato`, `avviso` |

Only `/voce` starts a call. The other addresses name the call they belong to and are refused when it is over.

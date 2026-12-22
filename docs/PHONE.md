# Call your Mac from the phone

Open a page in Safari on your iPhone, tap **Chiama il Mac**, and you are in the same conversation you would have sitting in front of it: you speak into the phone, Claude's answer comes out of the phone, and the Mac's screen is on the page, sharp enough to read. At home or outside, over your own [Tailscale](https://tailscale.com) network. There is no app to install on the phone, no developer account, no audio driver on the Mac and no service in between.

> **Status.** Tested on a Mac with the page in Chrome and in WebKit, and with simulated phones (echo, street noise, dropped lines). Not yet measured on many phones: see [what to look at](#if-something-sounds-wrong) if yours behaves differently.

## What you need

1. Tailscale on the Mac and on the phone, signed in with the **same account**, and *HTTPS Certificates* switched on for your network (login.tailscale.com › DNS). Safari gives the microphone only to an HTTPS page.
2. macOS 13 or later to see the screen; with macOS 12 the call is voice only.
3. An iPhone with iOS 16.4 or later. iOS 27.2 or later is better: some earlier versions crackle when a page uses echo cancellation ([WebKit bug 326286](https://bugs.webkit.org/show_bug.cgi?id=326286)).

## Pair the phone, once

1. On the Mac choose **Chiama dal telefono…** from the Voce menu. The first time macOS asks to let Voce record the screen: allow it, reopen Voce and choose the item again. Without it you can still talk.
2. Turn Tailscale on in the phone and point the camera at the code. It is good for three minutes and for one phone. *VPN On Demand* in the Tailscale app keeps it on by itself, so that a call is one tap.
3. In Safari tap **Chiama il Mac** and allow the microphone. Add the page to your bookmarks: from the next time that is all you need.

The first time, Tailscale requests an HTTPS certificate for this Mac. Certificates are listed in public logs, so **the Mac's name in your Tailscale network becomes public** and stays there. Only the name: the page cannot be reached from outside your network. If the name says too much, change it in Tailscale before pairing.

## During a call

| | |
|---|---|
| Speak, or speak over Claude | As in front of the Mac: a phrase ends with a short silence, and your voice stops the answer. |
| **Muto** | The microphone sends nothing. **Tieni premuto e parla** appears: only what you say while holding it is heard. Good for noisy places. |
| **Schermo** | Shows or hides the Mac's screen. Hidden, it uses no data. Pinch or tap twice to enlarge: the Mac sends more detail for the part you are reading. Turn the phone sideways for the whole width. |
| **Apri una nuova sessione di Claude** | Appears when nobody is going to answer: no session has voice, or it has been busy for a while. |
| **Riaggancia** | Ends the call, and so does closing the page. *Riaggancia il telefono* in the menu and the switch of the capsule do the same from the Mac. |

The Mac's own microphone is closed during a call, and goes back to what it was doing afterwards. If no Claude session has voice when you call, Voce opens one.

## What to expect when…

| | |
|---|---|
| the phone is locked or you change app | In a normal Safari tab the voice should go on; the picture stops and comes back with the page. A page added to the Home Screen may lose the microphone: use the bookmark. |
| the line drops | The call is kept for a minute. When the phone is back, Claude takes up the answer from the sentence it was saying, and says what it had ready meanwhile. |
| the Mac hangs up while the phone has no line | The call is over. A phone never starts one by itself: it takes a tap. |
| a phone call or Siri takes the microphone | The page says so and starts again by itself; if it does not, touch the screen. |
| there is steady noise around | Voce learns the level of the last seconds and listens above it. A lone cough or a slammed door may pause the answer for a second; it goes on by itself. |
| the Mac is locked, as it usually is when you are away | You see the lock screen. You can talk with Claude, who can work with files, commands and services but not with the apps. If no session has voice, the new one opens in a Terminal window of its own, because a locked Mac takes no keystrokes for a tab. |
| the Mac is asleep | It cannot be called. With a paired phone Voce keeps it awake while it is **plugged in**, with the display off (*Impostazioni › Resta sveglio per il telefono*). On battery, or with the lid closed, it sleeps. |

## Who can call

Whoever talks to Claude Code on your Mac can make it act, so there are three locks, all needed:

1. **Your network.** Voce listens on `127.0.0.1:18772` and opens nothing on the router. `tailscale serve` is the only way in, runs only while Voce does and leaves nothing in Tailscale's settings. That port cannot be published by Tailscale Funnel.
2. **Your account.** Tailscale says who is calling and overwrites any claim made by the caller. Only the account that owns the Mac gets an answer, not other people in the same network.
3. **Your phone.** The code on the Mac's screen gives the phone a secret that the page itself cannot read. The Mac keeps only its fingerprint. Requests from other sites open in the same browser are refused.

*Dimentica i telefoni abbinati* closes the way in and makes every phone start again from the code. Whoever holds your unlocked phone can call the Mac: use it if you lose one.

Sound and picture travel between the two devices and nowhere else, inside Tailscale's encryption. What you say is then transcribed and answered exactly as in front of the Mac, with the same services ([privacy notes](SETUP.md#privacy-and-permissions)). `audio.log` receives figures every few seconds (loudness, lost audio, pictures drawn), never words or sound.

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

`scripts/test-mac.sh` checks who may come in, the messages, the sound code and the flow of pictures, in a few seconds and without permissions. `tests/phone-call.sh` runs whole calls on the Mac alone, silently: the page in a Chromium browser and in WebKit, or phones made of code with their own troubles (`ENGINES="drop echo-20 street"`, see `tests/phone-virtual.js`). It never reaches the real services that can act on the Mac.

The page and the Mac speak over two WebSockets, so that a heavy picture never holds up a word:

| Line | Phone → Mac | Mac → phone |
|---|---|---|
| `/voce`, `/voce/<call>` | 40 ms of 16 kHz, 16-bit sound after four bytes (kind, whether a reply is playing); only the four bytes when muted. JSON: `finito`, `muto`, `premi`, `lascia`, `nuova`, `misure`, `riaggancia` | 24 kHz sound after eight bytes (kind, reply number). JSON: `chiamata`, `stato`, `riga`, `parziale`, `fine`, `basta`, `eco`, `vivo`, `chiusa` |
| `/schermo/<call>` | the number of each picture as it arrives; JSON: `vista` (width wanted), `intero` | H.264 with start codes after twelve bytes (kind, whole or not, number, time). JSON: `formato`, `avviso` |

Only `/voce` starts a call. The other addresses name the call they belong to and are refused when it is over.

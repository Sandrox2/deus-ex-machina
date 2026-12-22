# Deus ex Machina

**Talk to Claude Code. Watch your Mac do the work.**

The best voice assistants answer in half a second and know nothing about your work: they cannot see your files, your mail or the app in front of you. The agents that have all the context and the tools, like Claude Code, take ten or twenty seconds a turn, which is too slow to talk to.

Deus ex Machina puts a fast voice in front of the agent you already use. A simple command runs on the Mac in a fraction of a second, and everything else reaches Claude with the full context and what is on your screen.

Say *“Apri Safari”* and Safari opens. Ask *“Who should I call back?”* and the same Claude Code session can work through the context, files and tools you have given it. Speak over the answer and playback stops so you can change direction.

Deus ex Machina connects a live microphone, a streaming voice and control of Mac apps to the Claude Code session you already use. The spoken commands and skills are currently in **Italian**. The English translations below explain the examples.

[Set up your Mac](docs/SETUP.md) · [Explore the architecture](docs/ARCHITECTURE.md) · [Measure latency](docs/ARCHITECTURE.md#measuring-latency)

## Voce for macOS

Open **Voce.app** and choose *Accendi Voce* in its menu: if no session has voice yet, Claude Code starts in a Terminal tab and listens. With voice off the app stays open for dictation, and nothing of it is on the screen until you hold the key. The transcript window can stay closed. The menu shows the installed Git commit.

<img src="docs/capsule.png" alt="The capsule in a conversation: listening, a live caption, Claude working, Claude speaking, push to talk, following you, a change of audio device. And the rest: dictation, a pause during a call, Claude not listening, a session to open, no microphone signal, no microphone" width="760">

The menu, or **Control + Option + Space** from any app, turns voice on and off, and so does the switch in the capsule while a conversation is on: off means no listening and no speech. The capsule shows your live microphone level and what it understood as you speak, and pauses by itself while another app is using the microphone for a call. Click the speech bubble for the conversation. The macOS app and Safari share the same local voice service.

### What you can do

| | |
|---|---|
| **Dictate in any app** | With no conversation open, hold Control and speak: the words are written where the cursor is while you say them, and corrected as the sentence goes on. Two taps leave it open, one more ends it. Click and change page meanwhile: the text ends up where you let go. |
| **Talk in a noisy place** | In a conversation, hold Control while you speak: from then on Voce hears only that. Two taps of Control go back to listening all the time. |
| **See whose turn it is** | **Claude lavora**: Claude is working. **In ascolto**: it waits for you; after twenty seconds the session goes idle (Claude Code 2.1.304 or later), so you can type in it, and speaking wakes it up. **Claude non ascolta**: nobody would hear you, write *voce* in that window. |
| **Move the voice** | With several Claude windows open, one click in the menu passes the voice to another that is waiting for it in the background. In any other, write *voce*. |
| **Show Claude the screen** | *“Guarda lo schermo”* (“look at the screen”) sends the picture together with your phrase. After *“seguimi”* (“follow me”) Claude watches what you do step by step and speaks only when it helps. *“Basta”* (“enough”) ends it. |
| **Correct it while it works** | Say it. The next click or keystroke of Mani, Claude’s hands on the Mac, is held back until Claude has read what you said. One already under way is not undone. |
| **Stop** | In a conversation, Escape twice: the voice stops, the phrase you were saying is dropped and Claude’s hands stay still until your next one. Claude reads *Fermati* (“stop”) as soon as it checks for new phrases; a command it has already started is not cut off. |
| **Use the Mac without voice** | Mani, the hands and eyes, work in every Claude session, spoken or typed. They work behind the window you are using, without waiting for you to stop. Claude is told to ask before a step that cannot be undone, such as sending or paying, and the ones that can be recognised by name are blocked until you say yes; a click by position on the screen is not recognised. *Mani: controllo del Mac* in the menu is the emergency stop. |

How each one behaves, with its limits, is in the [guide to Voce](docs/MAC.md).

[Build Voce.app](docs/MAC.md) · [See the latest changes](CHANGELOG.md)

### From your phone

Away from the desk, the same conversation works from an iPhone, over your own Tailscale network and nothing else: a small app that you build yourself and that iOS treats as a phone call, or a page in Safari with the Mac's screen on it. [Call your Mac from the phone](docs/PHONE.md)

## What we built

The first version had **2,148 lines of runtime code, two MCP servers, two skills and four components**. The eyes came later.

| Component | What it does | Technology |
|---|---|---|
| 👂 [Ears](src/ears/) | Detects when you speak, transcribes your voice on your Mac and writes dictation as you talk | Native audio detector or Silero in Safari, Parakeet, MLX |
| 👀 [Eyes](src/eyes/) | Tells Claude what is on screen when you speak, sends a picture when you ask and follows you step by step | macOS Accessibility, Cua Driver, macOS screen capture |
| 🗣️ [Voice](src/voice/) | Streams Claude’s answer and stops playback when you interrupt | ElevenLabs, optional Gemini TTS, macOS speech |
| 🧠 [Router](src/router/) | Chooses how to handle each request and starts preparing a decision while you speak | Local rules, Jev, Claude Code |
| 🙌 [Hands](src/hands/) | Inspects windows, clicks, types and uses native Mac commands | Cua Driver, AppleScript, macOS |

**MCP servers give Claude tools. Skills teach Claude when to use them.** The [Voce skill](skills/voce/SKILL.md) keeps the conversation going, checks for corrections and skips spoken acknowledgements after visible actions. The [Mani skill](skills/mani/SKILL.md) teaches Claude how to select a window, perform a gesture and check the result. What is true of one app only, such as Notes or Notion, is a [short note](skills/mani/app/) that arrives when Claude touches that app.

The repository includes the Voce MCP server and the launcher and bridge of the Mani MCP server. [Cua Driver](https://github.com/trycua) provides the Mani server executable and is installed separately.

## Why some commands feel instant

Opening a browser and deciding which customer to call require very different amounts of work. The router gives each request the shortest path it can handle.

```text
                         YOU SPEAK
                             │
                   Local transcription
                             │
             ┌───────────────┼────────────────┐
             ▼               ▼                ▼
         Local rules        Jev           Claude Code
         Exact match    Known action     Context & tools
          ~0.05 s         ~0.35 s           Seconds
             │               │                │
             └───────────────┼────────────────┘
                             ▼
                       YOUR MAC ACTS
```

These are illustrative times for individual steps. A full turn also includes detecting the end of speech, transcription, app response and, for spoken answers, voice generation.

| What you say | How it works |
|---|---|
| *“Apri Safari.”* — Open Safari. | A local rule opens Safari and keeps the microphone tab available. |
| *“Portami sulla pipeline commerciale.”* — Take me to the sales pipeline. | Jev can match your wording to a configured Notion page. The Mac opens its direct link. |
| *“Guarda la pipeline, confrontala con le ultime email e dimmi chi devo richiamare.”* — Compare the pipeline with recent emails and tell me who to call back. | Claude Code receives the full request and can use your connected tools. This example requires access to your email and pipeline. |

### A head start while you speak

Imagine saying *“Portami sulla pipeline…”* and pausing. The Mac has already transcribed part of the sentence. Jev can start choosing a destination during that pause. If you finish with *“…anzi, aspetta”* (“actually, wait”), the earlier choice is discarded.

Only the **router** gets this head start. Claude Code receives the final request. Jev can prepare a choice, but it never clicks or types from a partial transcript. A first command that is already complete and easy to correct, such as *“Apri YouTube e…”*, runs through the local rules while you are still speaking. Dictation is separate: it writes the words that have settled, wherever the cursor is or in Notes by voice.

The router now sends clear questions, corrections and longer requests straight to Claude. If Jev is still deciding when a command arrives, the default path waits at most another 600 ms for that choice.

## One night of measurements

During development on an Apple Silicon Mac, we asked for the same Notion sales pipeline in two different ways. The first path opened search and entered the page name. The second used the page ID and a decision that Jev had already started preparing.

| Recorded operation | Time |
|---|---:|
| Median local transcription across 171 samples | 120 ms |
| Open Safari, one run | 250 ms |
| Find the sales pipeline through Notion search | 2.45 s |
| Open the sales pipeline by direct link | **210 ms** |

The direct run was **about 11.7× faster**. These two observations include processing from receipt of the final audio through command completion. They exclude the silence before submission and any time the app takes to finish rendering. They are individual runs, with different wording and routing conditions.

We also found a delay in ordinary conversation. Of 109 requests sent to Jev in a later session, 105 returned no action. Replaying those transcripts offline through the new filter would skip **66 of 109** calls. In 64 of those cases Jev had returned no action after a median wait of **450 ms**. The other two now go to Claude for interpretation. This replay measures routing decisions. Live speed still depends on the Mac, network and Claude’s workload.

## Try it on your Mac

You need an Apple Silicon Mac, Safari, Python 3.11+, Claude Code, uv and Cua Driver. See the [installation guide](docs/SETUP.md) for permissions and API keys.

```bash
git clone https://github.com/Sandrox2/deus-ex-machina.git
cd deus-ex-machina
python3 scripts/setup.py --prepare
```

Review your local settings: Mani can operate any app the macOS permissions allow, see [Setup](docs/SETUP.md) to limit them. Then run the checks and register both MCP servers.

```bash
python3 scripts/setup.py --check
python3 scripts/setup.py --install
```

Start a new Claude Code session, type **“Parliamo a voce”**, then speak in Voce.app or press **Parla** in Safari. Allow microphone access. Try *“Apri Safari”* followed by *“Che cosa puoi fare?”*

### Sharing with a team

Each person installs their own copy on their Mac, signs in to their own Claude Code account and chooses their own voice, sites, Notion pages and permitted apps. The repository is public: keep credentials, recordings, logs and personal workspace files out of it.

By default microphone audio is transcribed locally. With cloud transcription each finished phrase goes to the service you choose. Jev can receive partial or final text and the frontmost app name. Claude receives requests that need its help, each with a line on what is on screen, and pictures of the screen when you ask it to look or to follow you, or when it checks something while working on the Mac. External speech providers receive answers for synthesis. The [privacy notes](docs/SETUP.md#privacy-and-permissions) explain what stays on disk and which settings to review.

## Repository map

```text
deus-ex-machina/
├── src/
│   ├── ears/       # Local speech recognition and live dictation
│   ├── eyes/       # What is on screen, and following you step by step
│   ├── voice/      # Voce MCP server and Safari microphone page
│   ├── router/     # Rules, early decisions and fallback
│   ├── hands/      # Mani launcher and bridge, window checks and Mac actions
│   └── config.py   # Per-user settings
├── macos/Voce/     # Native audio, capsule, menu and dictation
├── ios/            # The iPhone app for calls
├── skills/
│   ├── mani/       # How Claude operates the Mac, with a note for each app
│   └── voce/       # How Claude conducts a conversation
├── config/         # Examples only
├── scripts/        # Installation, releases, MCP checks and latency reports
├── tests/          # Offline routing, setup, app, phone and browser tests
└── docs/           # Setup and technical details
```

**Status** — Working prototype. Tested on one Mac. A clean installation on a second Mac is still pending. No license has been selected.

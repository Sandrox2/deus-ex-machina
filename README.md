# Deus ex Machina

**Talk to Claude Code. Watch your Mac do the work.**

The best voice assistants answer in half a second and know nothing about your work: they cannot see your files, your mail or the app in front of you. The agents that have all the context and the tools, like Claude Code, take ten or twenty seconds a turn, which is too slow to talk to.

Deus ex Machina puts a fast voice in front of the agent you already use. A simple command runs on the Mac in a fraction of a second, and everything else reaches Claude with the full context and what is on your screen.

Say *“Apri Safari”* and Safari opens. Ask *“Who should I call back?”* and the same Claude Code session can work through the context, files and tools you have given it. Speak over the answer and playback stops so you can change direction.

Deus ex Machina connects a live microphone, a streaming voice and control of Mac apps to the Claude Code session you already use. The spoken commands and skills are currently in **Italian**. The English translations below explain the examples.

[Set up your Mac](docs/SETUP.md) · [Explore the architecture](docs/ARCHITECTURE.md) · [Measure latency](docs/ARCHITECTURE.md#measuring-latency)

## Voce for macOS

Open **Voce.app** to launch Claude Code in a Terminal tab and start native audio. The transcript window can stay closed. The menu shows the installed Git commit.

<img src="docs/capsule.png" alt="Voce waiting, listening with a live caption, speaking, paused during a call and switched off" width="420">

The switch in the capsule turns voice on and off: off means no listening and no speech. Mani, with its eyes (`guarda`, the scene and a picture of the screen), keeps working for any Claude session, with or without voice, and has its own emergency stop in the menu. **Control + Option + Space** flips it from any app. The capsule shows your live microphone level and what it understood as you speak, turns purple when Claude works or speaks, and pauses by itself while another app is using the microphone for a call. Click the speech bubble for the conversation. The macOS app and Safari share the same local voice service.

Between a phrase and the next the Claude session is idle, not stuck waiting: you can type in it, and speaking wakes it up. With several windows open, the menu passes the voice from one to another. Say *“guarda lo schermo”* (“look at the screen”) and Claude sees it at once, or *“seguimi”* (“follow me”) and it watches what you do step by step. With no conversation open, hold Control and dictate: the words are written in any app while you speak.

[Build Voce.app](docs/MAC.md) · [See the latest changes](CHANGELOG.md)

### From your phone

Away from the desk, the same conversation works from an iPhone, over your own Tailscale network and nothing else: a small app that you build yourself and that iOS treats as a phone call, or a page in Safari with the Mac's screen on it. [Call your Mac from the phone](docs/PHONE.md)

## What we built

The first version had **2,148 lines of runtime code, two MCP servers, two skills and four components**.

| Component | What it does | Technology |
|---|---|---|
| 👂 [Ears](src/ears/) | Detects when you speak and transcribes your voice on your Mac | Native audio detector or Silero in Safari, Parakeet, MLX |
| 🗣️ [Voice](src/voice/) | Streams Claude’s answer and stops playback when you interrupt | ElevenLabs, optional Gemini TTS, macOS speech |
| 🧠 [Router](src/router/) | Chooses how to handle each request and starts preparing a decision while you speak | Local rules, Jev, Claude Code |
| 🙌 [Hands](src/hands/) | Inspects windows, clicks, types and uses native Mac commands | Cua Driver, AppleScript, macOS |

**MCP servers give Claude tools. Skills teach Claude when to use them.** The [Voce skill](skills/voce/SKILL.md) keeps the conversation going, checks for corrections and skips spoken acknowledgements after visible actions. The [Mani skill](skills/mani/SKILL.md) teaches Claude how to select a window, perform a gesture and check the result.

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

Only the **router** gets this head start. Claude Code receives the final request. Jev can prepare a choice, but it never clicks or types from a partial transcript. Live dictation in Notes is a separate feature that can write stable words as you speak.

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

By default microphone audio is transcribed locally. With cloud transcription each finished phrase goes to the service you choose. Jev can receive partial or final text and the frontmost app name. Claude receives requests that need its help. External speech providers receive answers for synthesis. The [privacy notes](docs/SETUP.md#privacy-and-permissions) explain what stays on disk and which settings to review.

## Repository map

```text
deus-ex-machina/
├── src/
│   ├── ears/       # Local speech recognition
│   ├── voice/      # Voce MCP server and Safari microphone page
│   ├── router/     # Rules, early decisions and fallback
│   ├── hands/      # Mani launcher, window checks and Mac actions
│   └── config.py   # Per-user settings
├── macos/Voce/     # Native audio and desktop controls
├── skills/
│   ├── mani/       # How Claude operates the Mac
│   └── voce/       # How Claude conducts a conversation
├── config/         # Examples only
├── scripts/        # Installation, MCP checks and latency reports
├── tests/          # Offline routing, setup and browser tests
└── docs/           # Setup and technical details
```

**Status** — Working prototype. Tested on one Mac. A clean installation on a second Mac is still pending. No license has been selected.

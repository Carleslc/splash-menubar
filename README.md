# Splash Menu Bar

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/carleslc)

A small macOS menu bar app that shows the state of the [Splash](https://github.com/incoai/splash) servers running on
your Mac and can stop them. SwiftUI (`MenuBarExtra`), no dependencies, about 16 MB
of memory.

It does not start Splash: it watches every `splash serve` on the Mac, whoever started it (a terminal, a script, another
app). If you want an app that also starts and configures Splash, see [LLMenuBar](https://github.com/jiiim/llmenubar),
which runs its own `splash serve`.

The interface is in English, or in Spanish when that is the Mac's language.

![The panel while Splash generates](docs/panel.png)

## What it shows

In the menu bar, a drop with an S (filled while a Splash runs, outlined otherwise) and, while it works:

- `82 t/s`: generation speed;
- `34%`: prefill progress (reading the prompt).

Click it for a panel with each running server:

- its port, its name and its state (starting, loading, warming up, ready, working);
- the loaded model;
- **memory**: a bar as long as the Mac's RAM, with the server's own memory and what it loaded on the GPU on top of it
  (the model and its cache), and a tick at Splash's memory limit;
- **context**: a bar with the tokens of the running request (prompt and generated) out of the model's context window;
- while it reads a prompt, its progress, speed and time left; while it generates, its speed and tokens;
- the speed of the last generation and Splash's averages;
- a **Stop Splash** button.

| Figure | Source | Exact? |
| --- | --- | --- |
| Port and pid | the server process, `python -m server.server --port N` (libproc) | exact |
| Name | your `names.json` (see below), or the program that started the server | exact |
| State | `~/Library/Application Support/Splash/runtime/serve-PORT.json` and `GET /status` | exact |
| Model, context window | `/status` → `instance.model`, `maximum_context_tokens` | exact |
| Memory (whole) | physical footprint (`proc_pid_rusage`) of the server and its engine, `splash serve-native` | exact: Activity Monitor's Memory |
| GPU part (blue) | `/status` → `memory_actual.current_bytes`, what Splash allocated with Metal | exact |
| Server part (purple) | memory − GPU part | exact |
| Limit (tick) | `/status` → `memory_governor.limit_bytes` | exact |
| Context in use | `active_requests[]` → `prompt_tokens + generated_tokens` of the running request (the largest one); when idle, the last request the app saw | exact; a request that ends between two polls gets the tokens Splash's counter (`decode_output_tokens`) generated since the last poll. Splash does not keep the last request, so right after the app starts it shows «—» until the first one |
| Prompt tokens read | `active_requests[].prompt_processed / prompt_tokens` | exact, but Splash moves it in chunks of up to 8192 tokens |
| Prefill % (≈) and time left | the above, carried forward between chunks at that request's prefill speed (tokens read / `age_ms` when the chunk moved); before its first chunk, Splash's average | approximate, marked «≈»; never ahead of the next real value (99% at most) |
| Generation tok/s | `generated_tokens` of the request between the first and the latest poll of its decode, once a second | approximate: in tests, at most 2.4 tok/s from the speed Splash logs for the whole reply; 10–15% off for replies shorter than 2 s |
| Splash's averages | `/status` → `metrics.decode_tokens_per_second`, `prefill_tokens_per_second` | Splash's averages since it started; the prefill one dips while a chunk is read, as Splash adds the time before the tokens |

If a server was started with `--api-key`, `/status` needs authentication and only the process is shown (port, pid,
memory).

## Naming servers

A server is shown with the name of the program that started it (`node`, `zsh`, `Terminal`…). To give it your own name,
click that name in the panel, type and press Return (Esc cancels; an empty name goes back to the default). Or, from a
terminal:

```sh
"/Applications/Splash Menu Bar.app/Contents/MacOS/SplashMenuBar" --name 8080 "Chat"
```

Names are kept in `~/Library/Application Support/Splash Menu Bar/names.json`, which you can also edit by hand (the app
reads it again when it changes). A rule matches by port, by text in the command line of the program that started the
server, or both; the first rule that matches wins:

```json
{
  "names": [
    { "port": 8080, "name": "Chat" },
    { "parent": "my-launcher.js", "name": "Agents" }
  ]
}
```

## Stopping a server

**Stop Splash** (it asks for confirmation) sends **SIGTERM to that server process only** (the pid `/status`
reports), after checking it still is the Splash on that port. Splash lets running requests finish, stops its engine and
exits, in about a second. The program that started it is left alone: if it restarts Splash on demand, it will.

## Build and run

Needs macOS 14 or later and the Xcode command line tools (Swift 5.10 or later).

```sh
scripts/build-app.sh            # builds build/Splash Menu Bar.app
open "build/Splash Menu Bar.app"
scripts/build-app.sh --install  # or installs it in /Applications
```

The app is signed ad hoc: build it on the Mac that runs it.

### Open at login

In the panel, the gear at the top right → **Open at Login**, or:

```sh
"/Applications/Splash Menu Bar.app/Contents/MacOS/SplashMenuBar" --login-item on   # off | status
```

It uses `SMAppService`: the app is listed in System Settings → General → Login Items, where it can be removed too. If
you move the app, turn it on again.

On macOS 26, if the icon does not show up, allow the app in System Settings → Menu Bar.

### Command line

```sh
swift build -c release
.build/release/SplashMenuBar --dump 10                 # prints the state every second for 10 s
.build/release/SplashMenuBar --snapshot panel.png 3    # renders the panel to a PNG after 3 s
.build/release/SplashMenuBar --stop 8080               # the panel's stop button
.build/release/SplashMenuBar --name 8080 "Chat"        # names a server (empty name: removes it)
.build/release/SplashMenuBar --render-icons build/icons  # the icons as PNG (drawn by Icon.swift)
# opens the panel from the app itself and prints its window size next to the menu bar
SPLASH_MENUBAR_PROBE=1 "build/Splash Menu Bar.app/Contents/MacOS/SplashMenuBar"
# saves the open panel as a PNG (as in docs/panel.png), in English and light mode
SPLASH_MENUBAR_PROBE=1 SPLASH_MENUBAR_CAPTURE=panel.png SPLASH_MENUBAR_APPEARANCE=light \
  "build/Splash Menu Bar.app/Contents/MacOS/SplashMenuBar" -AppleLanguages "(en)"
```

## How it was tested

With Splash 1.8.2 on an M4 Pro with 48 GB, Qwen4-35B-A3B UD-Q4_K_M models and streamed requests:

- memory: the total matched `top`, the GPU part Splash's `/status`;
- generation, with `unsloth/Qwen4-35B-A3B-GGUF` fully in memory (about 25 GB), its DFlash2 draft and contexts of 32K
  and 128K: in six replies of 830 to 1000 tokens, the panel read 73.3 to 80.2 tok/s mid-reply; Splash's log gave 75.2
  to 79.6 tok/s for the whole replies, at most 2.4 tok/s apart;
- prefill: on a 20 957-token prompt Splash's count went 0 → 39.1% → 78.2% → done; the estimate reached 78.1% just before
  the second step;
- context: 5.2K while reading a 5357-token prompt, 5.4K (5507 tokens) when done, as Splash reported;
- stop: Splash logged «Stopping» and exited in about 1 s with its engine.

## License

[MIT](LICENSE)

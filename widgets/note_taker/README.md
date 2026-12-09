# Note taker

Press the red button, or say **"hey canvas, take notes"**, and the panel
records the meeting and writes down what is said as it goes. Press **Stop**,
and an AI on your own network writes the notes: a title, a summary, the key
points, what was decided, who is to do what and by when, and what was left
open.

Voice control rests while it records, so nothing said in the meeting is
taken as a command; it listens again once the recording stops. (From
HomeCanvas 2.1 with the meeting recorder.)

- **Heard on the panel.** The words are made out on the Pi by the voice
  control's speech engine (sherpa-onnx, Moonshine), as they are said. When
  the recording stops, the voices are told apart: Speaker 1, Speaker 2…, to
  be given their names on the notes screen. English only, for now.
- **The sound is never kept.** It is held in memory for as long as a sentence
  takes, and only the words are written down.
- **Written by your own AI.** The transcript goes to an OpenAI-style server
  on your network (LocalAI, Ollama, LM Studio, llama.cpp's server), and to
  nowhere else. If it isn't answering and the computer it runs on is asleep,
  [PC control](../pc_control) can wake it first; otherwise the notes wait,
  and are written once it answers.
- **Then:** the notes are on the panel (the tile opens them), at
  `http://<panel>/addon/note_taker/` for a phone or computer at home while
  the dashboard editor is on (a browser signs in once, with a code the panel
  shows; a script can send a paired device's token as a bearer token),
  optionally sent to a paired phone or computer,
  and optionally written as a Markdown file into a folder (one that Syncthing
  or an Obsidian vault picks up, say).
- It stops by itself after ten quiet minutes, or three hours, so a meeting
  forgotten about isn't recorded all night.

Recording people is something to tell them about first.

## What it needs

1. **The panel's speech engine**: `bash ~/homecanvas/install.sh --voice`
   (again, if voice control is already set up: the note taker adds two small
   models).
2. **An AI server** on your network, with a model good at following
   instructions. Something like Qwen 3.5 9B on a graphics card with 8 GB or
   more writes an hour's notes in under a minute.

### LocalAI, for example

On a computer with an NVIDIA card and the NVIDIA container toolkit:

```yaml
# ~/localai/docker-compose.yml
services:
  localai:
    image: localai/localai:latest-gpu-nvidia-cuda-13
    restart: unless-stopped
    ports: ["8080:8080"]
    environment:
      LOCALAI_API_KEY: make-up-a-long-random-key
      LOCALAI_SINGLE_ACTIVE_BACKEND: "true"
      LOCALAI_WATCHDOG_IDLE: "true"          # lets the model go when idle
      LOCALAI_WATCHDOG_IDLE_TIMEOUT: 10m
    volumes: ["./models:/models", "./backends:/backends"]
    deploy:
      resources:
        reservations:
          devices: [{driver: nvidia, count: all, capabilities: [gpu]}]
```

```yaml
# ~/localai/models/qwen3.5-9b.yaml, beside Qwen_Qwen3.5-9B-Q4_K_M.gguf
# (from huggingface.co/bartowski/Qwen_Qwen3.5-9B-GGUF)
name: qwen3.5-9b
backend: llama-cpp
parameters:
  model: Qwen_Qwen3.5-9B-Q4_K_M.gguf
context_size: 32768
gpu_layers: 999
options:
  - use_jinja:true
  - enable_reasoning:off
```

Then `docker compose up -d`, and install the llama.cpp backend once, as the
container's own user so the server can read it:

```bash
docker exec -u ubuntu localai /local-ai backends install llama-cpp
docker compose restart
```

### On the panel

Settings → System → **Note taker**: the server's address
(`http://192.0.2.20:8080/v1`, or its `.local` name), the key, the model
(`qwen3.5-9b`), and **Try it**. Choose there which computer to wake, the
microphone (the default is the one voice control uses), a folder for
Markdown files, and who the notes are sent to.

Then put the **Note taker** tile on a page.

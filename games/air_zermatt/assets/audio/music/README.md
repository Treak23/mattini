# Air Zermatt Background Music

Drop your background music tracks into this folder (`games/air_zermatt/assets/audio/music/`).

## Supported Formats

- **`.mp3`** — **Recommended** (`256–320 kbps` stereo, 44.1 kHz or 48 kHz).
- **`.ogg`** — Supported (Ogg Vorbis).
- **`.wav`** — Supported (uncompressed PCM; larger file size).
- **`.m4a` / `.aac`** — **NOT supported by Godot 4.** Convert `.m4a` files to `.mp3` or `.ogg` before adding them here (for example: `ffmpeg -i input.m4a -codec:a libmp3lame -b:a 320k track_01.mp3`).

## Looping & Playlist Behavior

- `MusicPlayer` (`res://scripts/audio/music_player.gd`) scans `res://assets/audio/music/` automatically at startup (including `.import` entries inside exported `.pck` builds).
- **Single track:** Loops seamlessly (`loop = true`).
- **Multiple tracks:** Plays alphabetically and chains smoothly from one track to the next via `AudioStreamPlayer.finished`.
- Volume and ON/OFF state are controlled from the Pause Menu (`Esc` / `Start`) under **Music: ON/OFF** and **Music Volume (0–100%)**, and persisted in `user://audio_settings.cfg`.

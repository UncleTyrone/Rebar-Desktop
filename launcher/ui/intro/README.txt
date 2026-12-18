Dusk intro — line-for-line port of Likely7/Veyra-NRVideo qml/Veyra/DuskIntro.qml.

Scene plates (GPL-3.0, from Veyra qml/Veyra/):
  intro-sun.png, intro-sun-glow.png, intro-horizon.png, intro-grain.png, intro-vignette.png

Rebar wordmark layers (from Rebar.png via _temp/bake_rebar_layers2.py):
  wordmark-rebar.png, wordmark-rebar-glow.png,
  wordmark-rebar-re.png, wordmark-rebar-bar.png
  Hard exclusive seam at the 'b' ascender (RE left, BAR right) — no feather overlap.

Startup music (not GPL; authorized for Veyra runtime packages only):
  media/startup-music.mp3  (gitignored; optional)
  Drop beside these plates from the Likely7/Veyra-NRVideo portable release.
  apps/rebar/build.rs packs it into rebar.exe when the file is present.
  Beats: 0.16, 0.64, 0.79, 0.88, 1.12, 3.26 s — intro clock follows music position.

Packaged with the launcher (embed + Copy-LauncherTree): the scene + wordmark
  PNGs above and lib/Intro.ps1. Not packaged: Rebar.png (bake source), this README.

Driver: launcher/lib/Intro.ps1 (Veyra DuskIntro.qml port)
  Layers: RE @ 639 ms, BAR @ 1115 ms.
  Sun: sunUp = outCubic(at(1250,2650)); clipped to horizonY; visible only while sunUp > 0.
  Clock: followMusic → next = max(ms, musicPosition); hold until music starts.
  Music UI: IntroMusicPanel (play/pause + volume); soundtrack loops until the launcher closes.

Application icon: ../Rebar.ico (the wordmark's "R", scripts/make-icon.py) is the launcher window icon
  (taskbar / Alt-Tab) and the rebar.exe file icon (apps/rebar/build.rs links it as a Windows resource).

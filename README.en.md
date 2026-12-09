# Hatoba

English | [日本語](README.md)

Hatoba lets you play Windows HTML5 games on your Mac. Just open the game folder.

Website: https://hatoba.sudosan.net (supported games, privacy policy, support)

![A conversation on an RPG map](docs/images/screenshot-en-1.png)

## Features

- **Just open the folder.** Drag a game folder onto the window, or pick it with Open. Games bundled into a single .exe work too.
- **On-device translation.** Hatoba translates in-game text entirely on your Mac, so nothing is sent anywhere. The translation model (PLaMo 3 Translate 0.8B) is a one-time download from Settings.
- **Crisp at any size.** Choose from Bilinear, Nearest Neighbor, and Integer Scaling. WebGL games render at full Retina resolution, and large images can be upscaled 2x with waifu2x (experimental).
- **Safe by default.** Games can't go online or modify their folder unless you allow it, and Hatoba backs up every file before it is overwritten. Games are never allowed to run external commands.

![The original Japanese scene and the same scene translated into English](docs/images/screenshot-en-3.png)

![The same pixel art upscaled with Bilinear and Nearest Neighbor](docs/images/screenshot-en-4.png)

## Requirements

macOS 27 or later.

## Building

Open `Hatoba.xcodeproj` in Xcode 27.2 and build the Hatoba scheme. For command-line builds and tests, see [docs/development.md](docs/development.md) (in Japanese).

```sh
(cd Packages/HatobaKit/Sources/HatobaWeb/shim && npm install)
(cd Packages/HatobaKit && swift test)
```

The specification is in [docs/02-spec.md](docs/02-spec.md) and the architecture in [docs/architecture.md](docs/architecture.md) (both in Japanese).

## License

Hatoba is released under the [Apache License 2.0](LICENSE). Third-party software and model licenses are listed in [NOTICE](NOTICE).

The translation model (PLaMo 3 Translate) is not bundled with the app. You'll be asked to accept the PLaMo Community License before downloading it.

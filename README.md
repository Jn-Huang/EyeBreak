# EyeBreak

A small macOS menu bar app that reminds you to rest your eyes.

<p align="center"><img src="shots/how-it-works.svg" alt="Animated sketch: after 20 minutes of screen time the screen shows a 20-second break and the person rests their eyes. During a call the timer reaches 20:00, the break is held, and it comes after the call ends." width="80%"></p>

## Features

- **A break every 20 minutes.** After 20 minutes of screen time, a full-screen break asks
  you to rest your eyes for 20 seconds.
- **No breaks during meetings.** While you are on a call, even a muted one, the break
  waits. It comes after the call ends. The camera that
  [Posture](https://github.com/Jn-Huang/Posture) keeps on doesn't count as a call.

## Install

Requires macOS 14 and Swift 5.10 (Xcode or the Command Line Tools).

```bash
scripts/build-app.sh --install
open ~/Applications/EyeBreak.app
```

## License

MIT. See [LICENSE](LICENSE).

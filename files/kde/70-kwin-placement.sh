#!/bin/bash
# KWin's default "Smart" placement prefers empty screens, so windows and restored
# sessions end up on the virtual monitor. UnderMouse keeps them where the pointer
# is — the physical screen when you are sitting at it, the stream when you are not.
set -e
kwriteconfig6 --file kwinrc --group Windows --key Placement UnderMouse
qdbus6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true

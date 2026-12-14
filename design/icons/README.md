# TheOne · Th1

Both approved masters use the 20% darker lettering. Keep these 414 × 414 PNGs intact. The macOS build tools add the rounded tile, highlight and shadow.

| Icon | Default use | Restore from the repository root on macOS |
| --- | --- | --- |
| ![C1](C1-matte.png) C1 · Matte | Website, favicon and all five READMEs | `./scripts/set-icon.sh web C1` |
| ![C2](C2-glass.png) C2 · Glass | macOS app | `./scripts/set-icon.sh app C2` |

To switch one target, change the final argument to the other icon ID. The app needs a rebuild and reinstall for a change to appear in the Dock. The web target updates the shared image and its cache key.

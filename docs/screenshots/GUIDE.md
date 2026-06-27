# Screenshots — what to capture

Drop the PNGs in this folder with **exactly these names** and the README gallery
fills in automatically:

| File | What to show |
|---|---|
| `menubar.png`   | The menu-bar gauge (just the top-bar area with Halo's coloured ring + the `s·w` number). |
| `usage.png`     | **Usage** tab (Subscription mode): the 5-Hour and 7-Day rings + "weekly by model". |
| `trends.png`    | **Trends** tab: the daily-cost bar chart with the trend line + the summary below. |
| `speed.png`     | **Trends → Speed** card (swipe to it): response time by hour of day. |
| `code.png`      | **Code** tab: Today / This Week. |
| `spotlight.png` | **Spotlight** tab. |
| `api.png`       | **API mode** (⋯ → Mode → API): Usage tab with total cost + tokens + by-model. |

Optional extras you can also reference in the README: `trends-projects.png`
(the "By project" chart), `notifications.png` (the rules window).

## How to capture the popover (it closes when it loses focus)

A menu-bar popover disappears the moment you click elsewhere, so a normal drag
selection won't work. Use **window capture**, which grabs the popover (with its
shadow, on a transparent background):

1. Click Halo's menu-bar icon so the popover is open.
2. Press **⌘ + ⇧ + 4**, then press **Space** (the cursor becomes a camera).
3. Move over the popover so it highlights, and **click**.

You'll get `~/Desktop/Screen Shot ….png` — a clean, retina (@2x) shot of just the
popover. Rename it to the names above and move it here.

For `menubar.png`, capture a small strip of the top bar the same way (or
⌘+⇧+4 and drag a thin selection over the icon).

## Tips

- Capture in **light mode** for consistency (Halo's theme is light by default).
- Retina shots are ~680 px wide for a 340 pt popover — perfect for the README.
- If you want them all the same size, the popover is a fixed 340 × 524 pt.

---
title: "Project pages show a short film of each app, not a browser demo or a screen recording"
author: Mitchell
date: 2026-12-15
branch: main
cost: { minutes: 29, tokens: 536966 }
id: l-d8ca3223
scope: repo
status: active
src: agent
touches:
  - site/video/film.html
  - site/video/film-island.html
  - site/video/film-district.html
---

## Decided
Each personal project page (Island, District, Shipyard) shows one short film with music and nothing else to try. Mitchell asked for this on 2026-12-14: the try-it-in-the-browser demos and Island's old screen recording were removed. The films follow his app video style: close shots, large type, black, white and grey, 25 seconds, one licensed song.

## Tried and ruled out
- Recorded mock desktops with captions: he called that cut tacky.
- Keeping the browser demos beside the films: he chose films only.

## Watch out
- The song's licence (CC BY 4.0) needs the credit line wherever a film is shown. It is on every project page.
- The films have sound, so the player must not be muted or looped.

In the code:
- `filmMusic` and each build's `clip.src` in `lib/content.ts`; the player and credit in `app/projects/[slug]/page.tsx`.
- Web copies live in `public/demos/<slug>.mp4` (about 3 MB each) with `<slug>.jpg` posters. Film sources are in `~/Developer/shipyard/site/video`.
- `public/island-demo` and `public/district-demo` are gone; the `embed` field was removed from `Build`.

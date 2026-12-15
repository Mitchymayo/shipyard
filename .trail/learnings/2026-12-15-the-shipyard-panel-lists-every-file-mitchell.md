---
title: "The Shipyard panel lists every file in Downloads, up to five without a suggestion"
author: Mitchell
date: 2026-12-15
branch: list-all-files
cost: { minutes: 6, tokens: 64102 }
id: l-9c7b05d0
scope: repo
status: active
src: agent
touches:
  - src/main.swift
  - src/Yard.swift
---

## Decided
Files with no suggestion are listed too, newest first, with Keep, Trash and Show in Finder. Keep moves by kind (Mitchell asked for this): videos to Videos, or Movies when there is no Videos folder, pictures to Pictures, audio to Music, documents to Documents. Archives, installers, code and folders get no Keep. Mitchell thought the app was broken when his files were missing. He chose five at most, and the Mac version first; Windows follows once he likes it.
Fewer are shown when suggestions and undo rows fill the screen, because the panel does not scroll.
## Tried and ruled out
- Ten files: the panel gets too tall on a laptop. Every file with scrolling: more work on the shared glass panel. He picked five over both.
## Watch out
- A file URL remembers old details, so a replaced file can look unchanged. Clear them before comparing.
- Leave out downloads that are still arriving, so one cannot be trashed halfway.
In the code: roomForOthers in src/main.swift, others(than:), trash and key(for:) in src/Yard.swift, checks in verify/yard.

# Save card in the page (browser extension)

Approved by Hans on 2026-11-29.

## Why

After a save, the extension's only feedback was the toolbar badge (✓, !, a waiting count). Hans browses in Ardia, which folds extension icons into its sidebar, so a save gave no visible answer. He asked for a "save successful / save failed" pop-up.

## What

A small card, top right of the page the save came from:

- **Saving to Pigeon…** at once (extraction can take seconds), replaced in place by the result.
- **Saved to Pigeon**; **Link saved. Pigeon will fetch the article.** for a bare link.
- **Not sent yet. Pigeon will retry (N waiting).**, **Sign in to Pigeon. …**, **Allow Save to Pigeon to reach <host>. …**
- **Couldn't save: <reason>** (including links that are not web pages, such as `mailto:`).
- Success fades after 3 s, problems after 6 s; a click dismisses it. Screen readers hear it (`status`, `alert` for errors).
- Light and graphite dark from the web tokens in DESIGN.md.

The badge is unchanged. Background retries of queued saves show no card.

## Approaches

- **Card in the page (chosen).** Uses the activeTab grant the click, shortcut or menu already gives; no new permission; works in Safari. Can't draw on pages that refuse extension scripts (`chrome://`, the Web Store, PDF viewer), which keep the badge.
- **System notification.** Shows everywhere, but needs the `notifications` permission and OS permission, and piles up in Notification Center.

## Build notes

- `src/core/toast.ts`: outcome → message. `src/page/toast.ts`: the card, bundled as `toast.js` and injected like `extract.js` (a `func` sent as source text breaks once a compiler adds helpers).
- Closed shadow root on a custom element appended to `<html>` (a transformed or hidden `<body>` can't move or hide it, and page scripts can't read it); styles via `adoptedStyleSheets` and `style.setProperty`, which page CSP does not block (a `<style>` element or style attribute would be). Falls back to `<style>` where constructable sheets are missing.
- Each message carries a rising sequence number and the page drops older ones, so "Saving…" can never land after the result and a stuck injection blocks nothing. A generation counter on the host keeps an old timer from removing a newer card. `toast.js` is injected only when its function is missing.
- The badge tooltip uses the card's text, so the two can't drift.

## Not included

Settings for position or timing; a list of recent saves; a card for sign-in or waiting warnings raised by background retries.

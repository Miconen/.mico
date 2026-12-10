// NAME: mico declutter
// DESCRIPTION: Hide Spotify's ads, sponsored shelves and the podcast/audiobook
// filter chips, and fix the theme's slider colours. Selectors are Spotify's own data-testid values, read from the
// 1.3.13 client; if something reappears after an update, its testid changed.

(function declutter() {
  if (!document.head || !document.body) {
    setTimeout(declutter, 300);
    return;
  }

  const style = document.createElement("style");
  style.id = "mico-declutter";
  style.textContent = `
    [data-testid="home-ads-container"],
    [data-testid="home-ad-card"],
    [data-testid="home-dsa-message-banner"],
    [data-testid="embedded-ad"],
    [data-testid="embedded-ad-carousel"],
    [data-testid="concert-promo"],
    section:has([data-testid="sponsored-recommendation-modal-trigger"]),
    section:has([data-testid="embedded-ad-carousel"]) {
      display: none !important;
    }

    /* Catppuccin paints every part of the player's sliders (seek, volume)
       with the text colour, so the level doesn't show: dark track, light
       fill, Mauve while hovered. */
    .Root__now-playing-bar .x-progressBar-progressBarTrack,
    .Root__now-playing-bar .x-progressBar-sliderArea {
      background-color: var(--spice-surface1) !important;
    }
    .Root__now-playing-bar .x-progressBar-fillColor {
      background-color: var(--spice-text) !important;
    }
    .Root__now-playing-bar .x-progressBar-progressBarBg:hover .x-progressBar-fillColor,
    .Root__now-playing-bar .x-progressBar-progressFillColor {
      background-color: var(--spice-mauve) !important;
    }
  `;
  document.head.appendChild(style);

  // Chips carry no testid, so match their label. English and Finnish UI.
  const hiddenChips = new Set(["Podcasts", "Audiobooks", "Podcastit", "Äänikirjat"]);
  const chips = 'button[aria-checked], button[aria-pressed], [role="checkbox"]';
  let queued = false;
  const hideChips = () => {
    queued = false;
    for (const el of document.querySelectorAll(chips)) {
      if (hiddenChips.has(el.textContent.trim())) el.style.display = "none";
    }
  };
  // Spotify re-renders constantly; batch to one pass per frame.
  new MutationObserver(() => {
    if (!queued) {
      queued = true;
      requestAnimationFrame(hideChips);
    }
  }).observe(document.body, { childList: true, subtree: true });
  hideChips();
})();

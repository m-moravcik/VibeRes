// VibeRes website: menu bar glyph and popover, tabs, copy buttons and demo
// video playback. No dependencies; the page works without this file.
(function () {
  "use strict";

  var reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  var darkScheme = window.matchMedia("(prefers-color-scheme: dark)");
  var root = document.documentElement;
  function isDark() { return root.getAttribute("data-theme") === "dark"; }

  var live = document.createElement("p");
  live.className = "visually-hidden";
  live.setAttribute("aria-live", "polite");
  document.body.appendChild(live);
  function announce(text) { live.textContent = ""; setTimeout(function () { live.textContent = text; }, 30); }

  // ---------- Menu bar clock ----------
  var clock = document.querySelector("[data-clock]");
  if (clock) {
    var fmt = new Intl.DateTimeFormat(undefined, { weekday: "short", hour: "numeric", minute: "2-digit" });
    var tick = function () { clock.textContent = fmt.format(new Date()); };
    tick();
    setInterval(tick, 15000);
  }

  // ---------- Appearance (Light / Dark / System) ----------
  // The head script already applied the saved choice before first paint; this
  // wires the menu. The choice lives in this browser only.
  var STORE = "viberes-appearance";
  var THEME_COLORS = { light: "#eceaf6", dark: "#0f0d22" };
  function currentChoice() { return root.getAttribute("data-appearance") || "system"; }
  function applyAppearance(choice) {
    var dark = choice === "dark" || (choice === "system" && darkScheme.matches);
    var theme = dark ? "dark" : "light";
    var changed = root.getAttribute("data-theme") !== theme;
    root.setAttribute("data-appearance", choice);
    root.setAttribute("data-theme", theme);
    document.querySelectorAll('meta[name="theme-color"]').forEach(function (m) { m.setAttribute("content", THEME_COLORS[theme]); });
    if (changed) document.dispatchEvent(new CustomEvent("viberes:themechange"));
  }
  applyAppearance(currentChoice());
  darkScheme.addEventListener("change", function () { if (currentChoice() === "system") applyAppearance("system"); });

  var apControl = document.querySelector("[data-appearance-control]");
  var apButton = document.getElementById("appearance-button");
  var apMenu = document.getElementById("appearance-menu");
  if (apControl && apButton && apMenu) {
    apControl.hidden = false;
    var items = Array.prototype.slice.call(apMenu.querySelectorAll('[role="menuitemradio"]'));
    var LABELS = { light: "Light", dark: "Dark", system: "System" };
    function renderChoice() {
      var choice = currentChoice();
      items.forEach(function (item) { item.setAttribute("aria-checked", String(item.dataset.choice === choice)); });
      apButton.setAttribute("aria-label", "Appearance: " + LABELS[choice]);
    }
    function openMenu(focusIndex) {
      apMenu.hidden = false;
      apButton.setAttribute("aria-expanded", "true");
      apMenu.classList.remove("is-opening"); void apMenu.offsetWidth; apMenu.classList.add("is-opening");
      var checked = items.findIndex(function (i) { return i.getAttribute("aria-checked") === "true"; });
      var index = typeof focusIndex === "number" ? focusIndex : Math.max(0, checked);
      items[(index + items.length) % items.length].focus();
    }
    function closeMenu(returnFocus) {
      if (apMenu.hidden) return;
      apMenu.hidden = true;
      apButton.setAttribute("aria-expanded", "false");
      if (returnFocus) apButton.focus();
    }
    renderChoice();
    apButton.addEventListener("click", function () { if (apMenu.hidden) openMenu(); else closeMenu(false); });
    apButton.addEventListener("keydown", function (event) {
      if (event.key === "ArrowDown") { event.preventDefault(); openMenu(); }
      if (event.key === "ArrowUp") { event.preventDefault(); openMenu(items.length - 1); }
    });
    items.forEach(function (item, i) {
      item.addEventListener("click", function () {
        var choice = item.dataset.choice;
        try { if (choice === "system") localStorage.removeItem(STORE); else localStorage.setItem(STORE, choice); } catch (e) {}
        applyAppearance(choice);
        renderChoice();
        closeMenu(true);
        announce("Appearance: " + LABELS[choice]);
      });
      item.addEventListener("keydown", function (event) {
        var next = null;
        if (event.key === "ArrowDown") next = items[(i + 1) % items.length];
        if (event.key === "ArrowUp") next = items[(i - 1 + items.length) % items.length];
        if (event.key === "Home") next = items[0];
        if (event.key === "End") next = items[items.length - 1];
        if (next) { event.preventDefault(); next.focus(); }
        if (event.key === "Escape") { event.preventDefault(); closeMenu(true); }
        if (event.key === "Tab") closeMenu(false);
      });
    });
    document.addEventListener("click", function (event) {
      if (!apControl.contains(event.target)) closeMenu(false);
    });
  }

  // ---------- Menu bar glyph ----------
  // The switch animation of VibeRes/UI/MenuBarIcon.swift: the window grows
  // from its corner to fill the screen with a damped spring, holds, and eases
  // back. Same beats and curves; the 0.6 s wait for the displays to flicker is
  // skipped because nothing flickers here.
  var SMALL = { w: 6.6, h: 4.4 };
  var BIG = { w: 11.2, h: 6.0 };
  function progress(t, a, b) { return Math.min(1, Math.max(0, (t - a) / (b - a))); }
  function easeInOut(u) { return u < 0.5 ? 4 * u * u * u : 1 - Math.pow(-2 * u + 2, 3) / 2; }
  function spring(u) { return 1 - (1 - u) * Math.exp(-3 * u) * Math.cos(2 * Math.PI * u); }
  function growth(t) {
    var out = spring(progress(t, 0.6, 1.35));
    var back = easeInOut(progress(t, 1.75, 2.3));
    return out * (1 - back);
  }

  var glyphWindows = Array.prototype.slice.call(document.querySelectorAll(".glyph-window"));
  var animating = false;
  function playGlyph() {
    if (reduceMotion.matches || animating) return;
    animating = true;
    var start = null;
    var startPhase = 0.6;
    var endPhase = 2.4;
    function frame(now) {
      if (start === null) start = now;
      var t = startPhase + (now - start) / 1000;
      var u = t >= endPhase ? 0 : growth(t);
      glyphWindows.forEach(function (rect) {
        rect.setAttribute("width", (SMALL.w + (BIG.w - SMALL.w) * u).toFixed(3));
        rect.setAttribute("height", (SMALL.h + (BIG.h - SMALL.h) * u).toFixed(3));
      });
      if (t < endPhase) requestAnimationFrame(frame); else animating = false;
    }
    requestAnimationFrame(frame);
  }

  var glyphButton = document.getElementById("glyph-button");
  var popover = document.getElementById("glyph-popover");
  function setPopover(open, returnFocus) {
    if (!glyphButton || !popover) return;
    glyphButton.setAttribute("aria-expanded", String(open));
    glyphButton.setAttribute("aria-label", open ? "Close the VibeRes menu" : "Open the VibeRes menu");
    popover.hidden = !open;
    if (open) {
      popover.classList.remove("is-opening");
      void popover.offsetWidth;
      popover.classList.add("is-opening");
    } else if (returnFocus) {
      glyphButton.focus();
    }
  }
  if (glyphButton && popover) {
    glyphButton.addEventListener("click", function () {
      var open = glyphButton.getAttribute("aria-expanded") !== "true";
      setPopover(open, false);
      if (open) playGlyph();
    });
    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && !popover.hidden) setPopover(false, true);
    });
    document.addEventListener("click", function (event) {
      if (!popover.hidden && !popover.contains(event.target) && !glyphButton.contains(event.target)) setPopover(false, false);
    });
    popover.addEventListener("click", function (event) {
      if (event.target.closest("a")) setPopover(false, false);
    });
  }
  // Greet once on load, so the icon in the page's menu bar reads as alive.
  setTimeout(playGlyph, 900);

  // ---------- Tabs ----------
  document.querySelectorAll('[role="tablist"]').forEach(function (list) {
    var tabs = Array.prototype.slice.call(list.querySelectorAll('[role="tab"]'));
    function select(tab, focus) {
      tabs.forEach(function (t) {
        var on = t === tab;
        t.setAttribute("aria-selected", String(on));
        t.tabIndex = on ? 0 : -1;
        var panel = document.getElementById(t.getAttribute("aria-controls"));
        if (panel) {
          panel.hidden = !on;
          if (on) { panel.classList.remove("is-entering"); void panel.offsetWidth; panel.classList.add("is-entering"); }
        }
        document.querySelectorAll('[data-for="' + t.getAttribute("aria-controls") + '"]').forEach(function (text) { text.hidden = !on; });
      });
      if (focus) tab.focus();
      document.dispatchEvent(new CustomEvent("viberes:tabchange"));
    }
    tabs.forEach(function (tab, i) {
      tab.addEventListener("click", function () { select(tab, false); });
      tab.addEventListener("keydown", function (event) {
        var next = null;
        if (event.key === "ArrowRight") next = tabs[(i + 1) % tabs.length];
        if (event.key === "ArrowLeft") next = tabs[(i - 1 + tabs.length) % tabs.length];
        if (event.key === "Home") next = tabs[0];
        if (event.key === "End") next = tabs[tabs.length - 1];
        if (next) { event.preventDefault(); select(next, true); }
      });
    });
  });

  // ---------- Copy buttons ----------
  document.querySelectorAll(".copy-btn").forEach(function (button) {
    button.addEventListener("click", function () {
      var source = document.getElementById(button.dataset.copy);
      if (!source || !navigator.clipboard) return;
      var clone = source.cloneNode(true);
      clone.querySelectorAll(".prompt").forEach(function (p) { p.remove(); });
      navigator.clipboard.writeText(clone.textContent.replace(/\s+/g, " ").trim()).then(function () {
        button.textContent = "Copied";
        button.dataset.state = "done";
        announce("Command copied to the clipboard");
        setTimeout(function () { button.textContent = "Copy"; delete button.dataset.state; }, 2000);
      });
    });
  });

  // ---------- Demo videos ----------
  // Without JavaScript the videos keep native controls. Here they lose them,
  // play muted while on screen, and get one Pause/Play button in the device's
  // chin or base. With Reduce Motion they wait for a click.
  var PLAY = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M4 2.5v11l9-5.5z"/></svg>';
  var PAUSE = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 2.5h3v11h-3zM9.5 2.5h3v11h-3z"/></svg>';

  // The demos start once the page has loaded, so their video does not
  // compete with the page's own images.
  var loaded = document.readyState === "complete";

  document.querySelectorAll("[data-demo]").forEach(function (screen) {
    var videos = Array.prototype.slice.call(screen.querySelectorAll("video"));
    var figure = screen.closest("figure");
    var slot = figure && figure.querySelector("[data-demo-control]");
    var userPaused = reduceMotion.matches;
    var inView = false;

    var toggle = document.createElement("button");
    toggle.type = "button";
    toggle.className = "play-toggle";
    (slot || screen).appendChild(toggle);

    function visibleVideo() {
      return videos.filter(function (v) {
        return v.classList.contains(isDark() ? "only-dark" : "only-light");
      })[0] || videos[0];
    }
    function render() {
      var playing = !userPaused;
      // Tab panels share one control slot; only the shown panel's button shows.
      toggle.hidden = screen.hidden;
      toggle.innerHTML = (playing ? PAUSE : PLAY) + "<span>" + (playing ? "Pause demo" : "Play demo") + "</span>";
    }
    function sync() {
      var active = visibleVideo();
      videos.forEach(function (v) { if (v !== active) v.pause(); });
      if (inView && loaded && !userPaused) {
        var attempt = active.play();
        if (attempt && attempt.catch) attempt.catch(function () { userPaused = true; render(); });
      } else {
        active.pause();
      }
      render();
    }

    // Nothing loads until a video plays: the poster stands in until then, and
    // the other theme's video and the hidden tabs' videos never load at all.
    videos.forEach(function (v) { v.removeAttribute("controls"); v.setAttribute("preload", "none"); });
    toggle.addEventListener("click", function () { userPaused = !userPaused; inView = true; loaded = true; sync(); });

    if ("IntersectionObserver" in window) {
      new IntersectionObserver(function (entries) { inView = entries[0].isIntersecting; sync(); }, { threshold: 0.3 }).observe(screen);
    } else {
      inView = true;
      sync();
    }
    if (!loaded) window.addEventListener("load", function () { loaded = true; sync(); });
    document.addEventListener("viberes:themechange", sync);
    document.addEventListener("viberes:tabchange", render);
    reduceMotion.addEventListener("change", function () { userPaused = reduceMotion.matches; sync(); });
    render();
  });
})();

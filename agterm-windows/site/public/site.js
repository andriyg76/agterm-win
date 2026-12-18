// Loaded synchronously in <head>: the language redirect has to run before the page paints.
(function () {
  var root = document.documentElement;
  root.classList.add("js");

  var pageLang = root.lang === "uk" ? "uk" : "en";
  var stored = null;
  try {
    stored = localStorage.getItem("lang");
  } catch (e) {}

  // An explicit choice wins. Without one only an English page follows the browser, so a shared
  // or crawled Ukrainian link is never bounced to English.
  var want = stored;
  if (!want && pageLang === "en") {
    var langs = navigator.languages && navigator.languages.length ? navigator.languages : [navigator.language || ""];
    for (var i = 0; i < langs.length; i++) {
      var code = String(langs[i]).toLowerCase().split("-")[0];
      if (code === "uk" || code === "en") {
        want = code;
        break;
      }
    }
  }

  function counterpart() {
    return document.querySelector('a.lang[hreflang]:not([aria-current])');
  }

  if (want && want !== pageLang) {
    var target = null;
    var alt = document.querySelector('link[rel="alternate"][hreflang="' + want + '"]');
    if (alt) {
      // hreflang URLs are absolute production URLs; keep the current host so previews stay on the preview.
      var u = new URL(alt.href);
      target = location.origin + u.pathname;
    }
    if (target) {
      location.replace(target + location.search + location.hash);
      return;
    }
  }

  document.addEventListener("DOMContentLoaded", function () {
    var link = counterpart();
    if (link) {
      link.addEventListener("click", function (ev) {
        try {
          localStorage.setItem("lang", link.getAttribute("hreflang"));
        } catch (e) {}
        if (location.hash) {
          ev.preventDefault();
          location.href = link.href.split("#")[0] + location.hash;
        }
      });
    }

    var header = document.querySelector("header.nav");
    var toggle = header && header.querySelector(".menu-toggle");
    if (!toggle) return;
    function setOpen(open) {
      header.classList.toggle("open", open);
      toggle.setAttribute("aria-expanded", String(open));
    }
    toggle.addEventListener("click", function () {
      setOpen(!header.classList.contains("open"));
    });
    header.querySelector("nav").addEventListener("click", function (ev) {
      if (ev.target.closest("a")) setOpen(false);
    });
    document.addEventListener("click", function (ev) {
      if (!header.contains(ev.target)) setOpen(false);
    });
    document.addEventListener("keydown", function (ev) {
      if (ev.key === "Escape" && header.classList.contains("open")) {
        setOpen(false);
        toggle.focus();
      }
    });
  });
})();

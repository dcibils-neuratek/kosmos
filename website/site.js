/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The site's one script: the menu button on a phone, and the stars behind
 * the home page's opening. Without JavaScript the menu is always open, as
 * a list under the logo, and the sky is plain night.
 */
(function () {
  var button = document.querySelector(".nav-toggle");
  var nav = document.getElementById("nav");
  if (button && nav) {
    button.addEventListener("click", function () {
      var open = nav.classList.toggle("open");
      button.setAttribute("aria-expanded", open ? "true" : "false");
    });
    document.addEventListener("keydown", function (e) {
      if (e.key === "Escape" && nav.classList.contains("open")) {
        nav.classList.remove("open");
        button.setAttribute("aria-expanded", "false");
        button.focus();
      }
    });
  }

  // **The stars.** A few hundred points, fixed by a seed so the sky is the
  // same at every visit, each twinkling slowly; still for a reader who asked
  // for less motion, and not drawn at all while the opening is off screen.
  var canvas = document.querySelector(".night .stars");
  if (!canvas || !canvas.getContext) return;
  var ctx = canvas.getContext("2d");
  var still = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  var stars = [], w = 0, h = 0, ratio = 1, seen = true;
  var seed = 7;
  function next() { seed = (seed * 16807) % 2147483647; return seed / 2147483647; }

  function size() {
    ratio = Math.min(window.devicePixelRatio || 1, 2);
    w = canvas.clientWidth; h = canvas.clientHeight;
    canvas.width = Math.round(w * ratio); canvas.height = Math.round(h * ratio);
    seed = 7; stars = [];
    var n = Math.round(w * h / 2600);
    for (var i = 0; i < n; i++) {
      stars.push({ x: next() * w, y: next() * h, r: next() < .92 ? .5 + next() * .7 : 1.1 + next() * .8,
                   a: .25 + next() * .6, s: .4 + next() * 1.4, p: next() * 6.283 });
    }
  }

  function draw(t) {
    ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
    ctx.clearRect(0, 0, w, h);
    for (var i = 0; i < stars.length; i++) {
      var s = stars[i];
      var a = still ? s.a : s.a * (.65 + .35 * Math.sin(t / 1000 * s.s + s.p));
      ctx.globalAlpha = a;
      ctx.fillStyle = s.r > 1.1 ? "#dfe7ff" : "#ffffff";
      ctx.beginPath(); ctx.arc(s.x, s.y, s.r, 0, 6.283); ctx.fill();
    }
    ctx.globalAlpha = 1;
  }

  function frame(t) {
    if (seen) draw(t);
    if (!still) window.requestAnimationFrame(frame);
  }

  size();
  draw(0);
  window.addEventListener("resize", function () { size(); draw(0); });
  if ("IntersectionObserver" in window) {
    new IntersectionObserver(function (e) { seen = e[0].isIntersecting; }).observe(canvas);
  }
  if (!still) window.requestAnimationFrame(frame);
})();

/*
 * Screenshots open large: a click shows the picture as big as the window
 * allows, a second click its real pixels (scrolled when larger than the
 * window), Escape or a click outside closes it, and the arrow keys move to
 * the page's next and previous one. The portrait, the cover and the
 * drawings are not screenshots, and are left alone.
 */
(function () {
  var pics = Array.prototype.slice.call(document.querySelectorAll(
    "figure.screen img, figure.tile img, figure.shot img"));
  if (!pics.length) return;

  var box = document.createElement("div");
  box.className = "lightbox";
  box.hidden = true;
  box.setAttribute("role", "dialog");
  box.setAttribute("aria-modal", "true");
  box.setAttribute("aria-label", "Screenshot");
  box.innerHTML =
    '<button class="lb-close" type="button" aria-label="Close">×</button>' +
    '<div class="lb-stage"><img alt=""></div>' +
    '<p class="lb-caption"></p>';
  document.body.appendChild(box);

  var stage = box.querySelector(".lb-stage");
  var big = box.querySelector("img");
  var caption = box.querySelector(".lb-caption");
  var close = box.querySelector(".lb-close");
  var at = -1, opener = null;

  function show(i) {
    at = (i + pics.length) % pics.length;
    var pic = pics[at];
    var fig = pic.closest("figure");
    var cap = fig && fig.querySelector("figcaption");
    box.classList.remove("actual");
    big.src = pic.currentSrc || pic.src;
    big.alt = pic.alt;
    if (cap) caption.innerHTML = cap.innerHTML; else caption.textContent = pic.alt;
  }

  function open(i) {
    opener = document.activeElement;
    show(i);
    box.hidden = false;
    document.documentElement.classList.add("lb-open");
    close.focus();
  }

  function shut() {
    box.hidden = true;
    big.removeAttribute("src");
    document.documentElement.classList.remove("lb-open");
    if (opener && opener.focus) opener.focus();
  }

  pics.forEach(function (pic, i) {
    pic.classList.add("zoomable");
    pic.tabIndex = 0;
    pic.setAttribute("role", "button");
    pic.setAttribute("aria-label", "Open larger: " + (pic.alt || "screenshot"));
    pic.addEventListener("click", function () { open(i); });
    pic.addEventListener("keydown", function (e) {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); open(i); }
    });
  });

  /* Fitted, then its real pixels; a picture smaller than the window is
   * already at its real size, and stays. */
  big.addEventListener("click", function (e) {
    e.stopPropagation();
    if (big.naturalWidth > stage.clientWidth || big.naturalHeight > stage.clientHeight) {
      box.classList.toggle("actual");
    }
  });

  close.addEventListener("click", shut);
  box.addEventListener("click", function (e) {
    if (e.target === box || e.target === stage) shut();
  });

  document.addEventListener("keydown", function (e) {
    if (box.hidden) return;
    if (e.key === "Escape") shut();
    else if (e.key === "ArrowRight") show(at + 1);
    else if (e.key === "ArrowLeft") show(at - 1);
  });
})();

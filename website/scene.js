"use strict";

const canvas = document.querySelector("#terrain");
const ctx = canvas.getContext("2d");
const WIDTH = 640;
const HEIGHT = 286;
const CYCLE = 8_000;
const TRAVEL = 6_400;
const steps = [...document.querySelectorAll(".steps li")];
let visible = true;
let lastProgress = -1;
const motion = matchMedia("(prefers-reduced-motion: reduce)");
const marks = {};
for (const [name, source] of Object.entries({ parra: "parra.png", claude: "claude.svg", codex: "codex.svg" })) {
  const image = new Image();
  image.addEventListener("load", () => draw());
  image.src = source;
  marks[name] = image;
}
const route = [[2, 7], [5, 7], [5, 5], [8, 5], [8, 3], [11, 3], [11, 1], [14, 1]];
const stations = [[2, 7], [6, 5], [10, 3], [14, 1]];
let animation = 0;

function iso(x, y, height = 0) {
  return [227 + (x - y) * 25, 52 + (x + y) * 12 - height];
}

function polygon(points, color) {
  ctx.fillStyle = color;
  ctx.beginPath();
  points.forEach(([x, y], index) => index ? ctx.lineTo(x, y) : ctx.moveTo(x, y));
  ctx.closePath();
  ctx.fill();
}

function block(x, y, z, w, d, h, palette) {
  const a = iso(x, y, z + h);
  const b = iso(x + w, y, z + h);
  const c = iso(x + w, y + d, z + h);
  const e = iso(x, y + d, z + h);
  const [top, left, right] = palette;
  polygon([e, c, iso(x + w, y + d, z), iso(x, y + d, z)], left);
  polygon([b, c, iso(x + w, y + d, z), iso(x + w, y, z)], right);
  polygon([a, b, c, e], top);
}

function rect(x, y, w, h, fill) {
  ctx.fillStyle = fill;
  ctx.fillRect(Math.round(x), Math.round(y), w, h);
}

function tree(x, y) {
  block(x + .38, y + .38, 0, .18, .18, 11, ["#8a603a", "#6f4c2c", "#4c3528"]);
  for (let tier = 0; tier < 3; tier++) {
    const size = .60 - tier * .15;
    block(x + (.94 - size) / 2, y + (.94 - size) / 2, 8 + tier * 5, size, size, 6, ["#a8c653", "#7b9a38", "#456525"]);
  }
}

function drawMark(name, x, y, size) {
  const image = marks[name];
  if (image?.complete && image.naturalWidth) {
    ctx.imageSmoothingEnabled = true;
    ctx.drawImage(image, x, y, size, size);
  }
}

function badge(x, y, type, active) {
  const colors = [
    ["#e2e7e3", "#b0bdb9", "#738683"],
    ["#ffda62", "#d99a26", "#a68128"],
    ["#f1c4a0", "#cf8c69", "#a1513a"],
    ["#bed66b", "#89a444", "#5d7b36"]
  ];
  block(x - .66, y - .66, 0, 1.32, 1.32, 8, colors[type]);
  const [sx, sy] = iso(x, y, 30);
  const width = type === 2 ? 76 : 56;
  const left = sx - width / 2;
  const top = sy - 48;
  const border = active ? "#805200" : "#2b3021";
  rect(left + 5, top + 6, width, 50, "#3a4a3358");
  rect(left, top, width, 50, border);
  rect(left + 3, top + 3, width - 6, 44, colors[type][0]);
  rect(left + 3, top + 42, width - 6, 5, colors[type][1]);
  const icon = "#263025";

  if (type === 0) {
    rect(sx - 8, top + 8, 16, 22, icon);
    rect(sx - 5, top + 6, 10, 25, icon);
    rect(sx - 12, top + 22, 3, 12, icon);
    rect(sx + 9, top + 22, 3, 12, icon);
    rect(sx - 10, top + 33, 20, 3, icon);
    rect(sx - 2, top + 35, 4, 5, icon);
    for (let line = 0; line < 3; line++) rect(sx - 5, top + 12 + line * 5, 5, 2, "#a0ada7");
  } else if (type === 1) {
    drawMark("parra", sx - 25, top - 1, 50);
  } else if (type === 2) {
    drawMark("claude", sx - 30, top + 9, 26);
    drawMark("codex", sx + 5, top + 9, 26);
  } else {
    rect(sx - 17, top + 15, 34, 17, icon);
    rect(sx - 14, top + 18, 28, 11, "#f2f5dc");
    rect(sx - 11, top + 22, 16, 3, icon);
    rect(sx + 8, top + 20, 2, 7, icon);
  }
}

const terrain = [
  [12, 15], [9, 16], [8, 16], [6, 15], [4, 14],
  [3, 12], [1, 10], [0, 8], [0, 7], [1, 5]
].flatMap(([first, last], y) => Array.from({ length: last - first + 1 }, (_, i) => [first + i, y]));
terrain.sort(([x1, y1], [x2, y2]) => x1 + y1 - x2 - y2);

function draw(progress = lastProgress) {
  lastProgress = progress;
  ctx.clearRect(0, 0, WIDTH, HEIGHT);
  ctx.save();
  ctx.translate(8, -25);
  for (const [x, y] of terrain) {
    const palette = ["#b4c968", "#aabd5b", "#a1b654", "#bacf6f"];
    const color = palette[(x * 11 + y * 17 + x * y) % palette.length];
    block(x, y, -13, .985, .985, 13, [color, "#826638", "#5f502b"]);
  }

  ctx.lineJoin = "bevel";
  function track(color, width) {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.beginPath();
    route.forEach(([x, y], index) => {
      const point = iso(x, y, 1);
      if (index) ctx.lineTo(...point);
      else ctx.moveTo(...point);
    });
    ctx.stroke();
  }
  track("#71843e", 22);
  track("#e4da9e", 17);
  ctx.setLineDash([6, 5]);
  track("#faf2c8", 2);
  ctx.setLineDash([]);

  const stage = progress < 0 ? -1 : Math.min(3, Math.floor(progress * 4));
  if (progress >= 0 && progress < 1) {
    const segment = progress * (route.length - 1);
    const index = Math.floor(segment);
    const mix = segment - index;
    const [x, y] = route[index].map((value, axis) => value + (route[index + 1][axis] - value) * mix);
    const [sx, sy] = iso(x, y, 3);
    rect(sx - 5, sy - 5, 10, 10, "#674818");
    rect(sx - 3, sy - 3, 6, 6, "#ffcd3b");
  }
  const objects = [
    ...[[12, 0], [14, 2], [10, 1], [13, 4], [8, 4], [7, 6], [3, 6], [1, 8], [4, 8], [6, 7], [11, 5]]
      .map(([x, y]) => ({ x, y, render: () => tree(x, y) })),
    ...stations.map(([x, y], i) => ({ x, y, render: () => badge(x, y, i, i === stage) }))
  ];
  objects.sort((a, b) => a.x + a.y - b.x - b.y);
  objects.forEach(object => object.render());
  ctx.restore();
}

function showStep(progress) {
  const live = progress >= 0;
  const position = progress * steps.length;
  steps[0]?.parentElement.classList.toggle("live", live);
  steps.forEach((step, index) => {
    const fill = live ? Math.max(0, Math.min(1, position - index)) : 1;
    step.style.setProperty("--fill", fill.toFixed(3));
    step.classList.toggle("on", live && fill > 0);
  });
}

function fitCanvas() {
  const scale = Math.max(1, Math.round(canvas.clientWidth * devicePixelRatio / WIDTH));
  if (canvas.width !== WIDTH * scale) {
    canvas.width = WIDTH * scale;
    canvas.height = HEIGHT * scale;
  }
  ctx.setTransform(scale, 0, 0, scale, 0, 0);
  draw();
}

function syncAnimation() {
  cancelAnimationFrame(animation);
  if (motion.matches || document.hidden || !visible) {
    if (motion.matches) {
      draw(-1);
      showStep(-1);
    }
    return;
  }
  const start = performance.now();
  function frame(now) {
    const progress = Math.min(1, ((now - start) % CYCLE) / TRAVEL);
    draw(progress);
    showStep(progress);
    animation = requestAnimationFrame(frame);
  }
  animation = requestAnimationFrame(frame);
}

new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting;
  syncAnimation();
}).observe(canvas);
new ResizeObserver(fitCanvas).observe(canvas);
motion.addEventListener("change", syncAnimation);
document.addEventListener("visibilitychange", syncAnimation);
fitCanvas();

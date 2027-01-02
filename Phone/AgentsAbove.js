// Variables used by Scriptable.
// These must be at the very top of the file. Do not edit.
// icon-color: deep-blue; icon-glyph: magic;

// AgentsAbove on your phone. The Mac app puts this file and perch.json in iCloud; this draws them.
const TINT = { claude: "#D97857", codex: "#1AA885", grok: "#8E8E93" };
const ORANGE = new Color("#FF9500");
const MAIN = Color.dynamic(new Color("#111318"), new Color("#F5F5F7"));
const SOFT = Color.dynamic(new Color("#6B6F7A"), new Color("#9A9DA8"));
const NEEDS = ["approval", "question", "failed"];

async function load() {
  try {
    const fm = FileManager.iCloud();
    const path = fm.joinPath(fm.documentsDirectory(), "perch.json");
    if (!fm.fileExists(path)) return null;
    await fm.downloadFileFromiCloud(path);
    return JSON.parse(fm.readString(path));
  } catch (e) {
    return null;
  }
}

function text(to, value, size, color, weight) {
  const t = to.addText(value);
  t.font = weight === "bold" ? Font.semiboldSystemFont(size) : Font.systemFont(size);
  if (color) t.textColor = color;
  t.lineLimit = 1;
  return t;
}

// A window that has reset since the Mac last looked is empty again.
function usedNow(l) {
  return l.resets && new Date(l.resets) <= new Date() ? 0 : Math.min(100, Math.max(0, l.used));
}

function headline(d) {
  const n = d.sessions.filter((s) => NEEDS.includes(s.phase)).length;
  const w = d.sessions.filter((s) => s.phase === "working").length;
  if (n) return n === 1 ? "1 needs you" : `${n} need you`;
  return w ? `${w} working` : "All quiet";
}

function bar(used, tint, width) {
  const c = new DrawContext();
  c.size = new Size(width, 5);
  c.opaque = false;
  c.respectScreenScale = true;
  const pill = (w, color) => {
    const p = new Path();
    p.addRoundedRect(new Rect(0, 0, w, 5), 2.5, 2.5);
    c.addPath(p);
    c.setFillColor(color);
    c.fillPath();
  };
  pill(width, new Color("#8E8E93", 0.3));
  if (used > 0) pill(Math.max(5, (width * used) / 100), used >= 90 ? new Color("#FF3B30") : used >= 75 ? ORANGE : new Color(tint));
  return c.getImage();
}

function limits(to, d, width, each) {
  let first = true;
  for (const u of d.usage) {
    for (const l of u.limits.slice(0, each)) {
      if (!first) to.addSpacer(8);
      first = false;
      const used = usedNow(l);
      const row = to.addStack();
      row.size = new Size(width, 0);
      text(row, each === 1 ? u.name : `${u.name} ${l.name.toLowerCase()}`, 11, SOFT);
      row.addSpacer();
      text(row, `${Math.round(used)}%`, 11, MAIN, "bold");
      to.addSpacer(3);
      const img = to.addImage(bar(used, TINT[u.agent], width));
      img.imageSize = new Size(width, 5);
    }
  }
}

function chats(to, d, most) {
  const order = (s) => (NEEDS.includes(s.phase) ? 0 : s.phase === "working" ? 1 : 2);
  const list = [...d.sessions].sort((a, b) => order(a) - order(b)).slice(0, most);
  for (const s of list) {
    to.addSpacer(7);
    const row = to.addStack();
    row.centerAlignContent();
    row.spacing = 7;
    const dot = row.addStack();
    dot.size = new Size(4, 26);
    dot.cornerRadius = 2;
    dot.backgroundColor = new Color(TINT[s.agent]);
    const col = row.addStack();
    col.layoutVertically();
    text(col, s.title, 12, MAIN);
    text(col, s.label, 10, NEEDS.includes(s.phase) ? ORANGE : SOFT);
  }
}

function build(d, family) {
  const w = new ListWidget();
  w.refreshAfterDate = new Date(Date.now() + 5 * 60 * 1000);
  const lock = family.startsWith("accessory");
  if (!lock) w.backgroundColor = Color.dynamic(new Color("#FFFFFF"), new Color("#1C1D22"));
  if (!d) {
    text(w, "AgentsAbove", 14, lock ? null : MAIN, "bold");
    text(w, "Turn on the iPhone in AgentsAbove on your Mac", 11, lock ? null : SOFT).lineLimit = 3;
    return w;
  }
  const waiting = d.sessions.some((s) => NEEDS.includes(s.phase));
  if (lock) {
    const top = d.usage.flatMap((u) => u.limits.slice(0, 1).map((l) => `${u.name} ${Math.round(usedNow(l))}%`));
    if (family === "accessoryInline") text(w, waiting ? headline(d) : [headline(d), top[0]].filter(Boolean).join(" · "), 12);
    else if (family === "accessoryCircular") {
      w.addAccessoryWidgetBackground = true;
      const n = d.sessions.filter((s) => NEEDS.includes(s.phase)).length;
      const peak = Math.max(0, ...d.usage.flatMap((u) => u.limits.map(usedNow)));
      text(w, n ? String(n) : `${Math.round(peak)}%`, n ? 22 : 15, null, "bold").centerAlignText();
      text(w, n ? "waiting" : "used", 9).centerAlignText();
    } else {
      text(w, headline(d), 14, null, "bold");
      for (const t of top.slice(0, 2)) text(w, t, 12);
    }
    return w;
  }
  w.setPadding(14, 14, 12, 14);
  const old = Date.now() - new Date(d.updated).getTime();
  if (family === "medium") {
    const row = w.addStack();
    const left = row.addStack();
    left.layoutVertically();
    left.size = new Size(165, 0);
    text(left, headline(d), 14, waiting ? ORANGE : MAIN, "bold");
    chats(left, d, 3);
    row.addSpacer();
    const right = row.addStack();
    right.layoutVertically();
    limits(right, d, 115, 1);
  } else {
    text(w, headline(d), 14, waiting ? ORANGE : MAIN, "bold");
    if (family === "large") chats(w, d, 5);
    w.addSpacer();
    limits(w, d, family === "large" ? 300 : 125, family === "large" ? 2 : 1);
  }
  w.addSpacer(6);
  const foot = w.addStack();
  text(foot, "Updated ", 9, SOFT);
  const when = foot.addDate(new Date(d.updated));
  when.applyRelativeStyle();
  when.font = Font.systemFont(9);
  when.textColor = old > 3600 * 1000 ? ORANGE : SOFT;
  return w;
}

const data = await load();
const widget = build(data, config.widgetFamily || "medium");
if (config.runsInWidget || config.runsInAccessoryWidget) Script.setWidget(widget);
else await widget.presentMedium();
Script.complete();

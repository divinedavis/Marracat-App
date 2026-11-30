// Small helpers for the phone homepage (src/MobileHome.jsx), kept apart so
// the Node tests can load them.

/// Black or white type, whichever reads better on `hex` (WCAG contrast).
export function inkOn(hex) {
  const v = parseInt(String(hex).replace("#", ""), 16);
  const lin = (c) => { c /= 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
  const l = 0.2126 * lin((v >> 16) & 255) + 0.7152 * lin((v >> 8) & 255) + 0.0722 * lin(v & 255);
  return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05) ? "#0A0A0A" : "#FFFFFF";
}

/// "Last day!", "Last 3 days!", or "Through Dec 20".
export function timeLeft(event) {
  if (!event) return "";
  if (event.daysLeft <= 1) return "Last day!";
  if (event.daysLeft <= 3) return `Last ${event.daysLeft} days!`;
  const end = new Date(event.ends + "T12:00:00Z");
  return "Through " + end.toLocaleDateString("en-US", { month: "short", day: "numeric", timeZone: "UTC" });
}

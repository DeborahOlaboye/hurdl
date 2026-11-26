"use client";

import { useEffect, useState } from "react";

/** Final submission closes Dec 3, 11:59pm PST. */
const DEADLINE = new Date("2026-12-03T23:59:00-08:00").getTime();
const DAY = 86_400_000;

function daysLeft(now: number) {
  return Math.max(0, Math.ceil((DEADLINE - now) / DAY));
}

/**
 * Computed in the browser after mount. A static page is built once, so a value rendered on
 * the server would go stale; before mount this renders nothing.
 */
export function DaysLeft() {
  const [days, setDays] = useState<number | null>(null);
  useEffect(() => {
    setDays(daysLeft(Date.now()));
    const id = setInterval(() => setDays(daysLeft(Date.now())), 60_000);
    return () => clearInterval(id);
  }, []);
  return <>{days ?? ""}</>;
}

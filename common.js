"use strict";
// Shared by the booking page and the staff page
const $ = (id) => document.getElementById(id);

async function api(path, { method = "GET", body, token, headers = {} } = {}) {
  const res = await fetch(SUPABASE_URL + path, {
    method,
    headers: {
      apikey: SUPABASE_KEY,
      "Content-Type": "application/json",
      ...(token ? { Authorization: "Bearer " + token } : {}),
      ...headers,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let data = null;
  try {
    data = text ? JSON.parse(text) : null;
  } catch {
    // not JSON: keep null
  }
  if (!res.ok) {
    const error = new Error((data && (data.message || data.error_code)) || "request failed");
    error.status = res.status;
    throw error;
  }
  return data;
}

function dateString(d) {
  return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0");
}

// 13 -> "1:00 PM", 13.5 -> "1:30 PM"
function clock(hours) {
  const h = Math.floor(hours);
  const m = Math.round((hours - h) * 60);
  return (h % 12 || 12) + ":" + String(m).padStart(2, "0") + (h < 12 ? " AM" : " PM");
}

function rangeLabel(start, end) {
  return clock(start) + " – " + clock(end);
}

// "13:30:00" (from the database) -> 13.5
function toHours(time) {
  const [h, m] = time.split(":").map(Number);
  return h + m / 60;
}

"use strict";

let courts = [];
let slotRequest = 0; // to ignore an old, slow answer

const MESSAGES = {
  SLOT_TAKEN: "Sorry, someone just booked that time. Please choose another.",
  BAD_NAME: "Please type your name (at least 2 letters).",
  BAD_PHONE: "Please type a mobile number like 09171234567.",
  BAD_TIME: "That time is no longer available. Please choose another.",
  BAD_EMAIL: "Please check your email address, or leave it empty.",
  BAD_GROUP: "Number of players must be from 1 to 20.",
  BAD_COURT: "That court is not available. Please choose another.",
  NOT_FULL: "Good news: that time is free now. Please choose it again to book.",
  ALREADY_WAITING: "You are already on the wait list for that time.",
  TOO_MANY: "This number already has 3 upcoming bookings.",
};

function messageFor(error) {
  if (error instanceof TypeError) return "No internet. Please try again.";
  return MESSAGES[error.message] || "Something went wrong. Please try again.";
}

function fillCourts() {
  const list = courts.filter((c) => String(c.hub_id) === $("hub").value);
  $("court").replaceChildren(...list.map((c) => new Option(c.court_name + " (₱" + c.hourly_rate + " per hour)", c.id)));
}

async function showSlots() {
  const request = ++slotRequest;
  const court = $("court").value;
  const date = $("date").value;
  $("slots").replaceChildren();
  showMode();
  if (!court || !date) return;

  try {
    const taken = await api("/rest/v1/rpc/taken_slots", { method: "POST", body: { p_court: Number(court), p_date: date } });
    if (request !== slotRequest) return;
    const busy = taken.map((t) => [toHours(t.start_time), toHours(t.end_time)]);
    const hours = Number($("hours").value);
    const now = new Date();
    const today = dateString(now);

    for (let hour = 6; hour + hours <= 22; hour++) {
      const past = date < today || (date === today && hour <= now.getHours());
      // taken if any part of the new booking overlaps an existing one
      const overlaps = busy.some(([start, end]) => hour < end && hour + hours > start);
      const label = document.createElement("label");
      const input = document.createElement("input");
      input.type = "radio";
      input.name = "slot";
      input.value = hour;
      input.disabled = past; // a full time can still be chosen, to join the wait list
      input.dataset.full = overlaps ? "yes" : "";
      const text = document.createElement("span");
      text.textContent = rangeLabel(hour, hour + hours) + (overlaps ? " (full: wait list)" : "");
      if (overlaps) label.className = "full";
      label.append(input, text);
      $("slots").append(label);
    }
    $("page-error").textContent = "";
  } catch (error) {
    if (request === slotRequest) $("page-error").textContent = messageFor(error);
  }
}

// The big button says what will happen: book, or join the wait list
function showMode() {
  const slot = document.querySelector('input[name="slot"]:checked');
  const full = !!slot && slot.dataset.full === "yes";
  $("book-button").textContent = full ? "Join the wait list" : "Book";
  $("full-note").hidden = !full;
  showSummary(slot, full);
}

// One line that repeats the choice and the price, before the customer presses the button
function showSummary(slot, full) {
  const court = courts.find((c) => String(c.id) === $("court").value);
  if (!slot || !court) {
    $("summary").textContent = "Choose a start time.";
    return;
  }
  const start = Number(slot.value);
  const hours = Number($("hours").value);
  const day = new Date($("date").value + "T00:00").toLocaleDateString("en-PH", { weekday: "short", month: "short", day: "numeric" });
  $("summary").textContent =
    court.court_name + " · " + day + " · " + rangeLabel(start, start + hours) +
    (full ? " · wait list" : " · ₱" + Number(court.hourly_rate) * hours + " at the hub");
}
$("slots").addEventListener("change", showMode);

$("hub").addEventListener("change", () => {
  fillCourts();
  showSlots();
});
$("court").addEventListener("change", showSlots);
$("date").addEventListener("change", showSlots);
$("hours").addEventListener("change", showSlots);

$("book-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  $("book-error").textContent = "";
  $("book-result").textContent = "";
  const slot = document.querySelector('input[name="slot"]:checked');
  if (!slot) {
    $("book-error").textContent = "Please choose a time.";
    return;
  }
  const button = $("book-button");
  button.disabled = true;
  try {
    if (slot.dataset.full === "yes") {
      const place = await api("/rest/v1/rpc/join_waitlist", {
        method: "POST",
        body: {
          p_court: Number($("court").value),
          p_date: $("date").value,
          p_start: Number(slot.value),
          p_hours: Number($("hours").value),
          p_name: $("name").value,
          p_phone: $("phone").value,
          p_group: Number($("group").value) || 0,
        },
      });
      $("book-result").textContent = "You are number " + place + " on the wait list. The hub will call you if the court opens.";
      return;
    }
    const code = await api("/rest/v1/rpc/create_booking", {
      method: "POST",
      body: {
        p_court: Number($("court").value),
        p_date: $("date").value,
        p_start: Number(slot.value),
        p_hours: Number($("hours").value),
        p_name: $("name").value,
        p_phone: $("phone").value,
        p_email: $("email").value,
        p_group: Number($("group").value) || 0,
      },
    });
    const start = Number(slot.value);
    $("book-result").textContent =
      "Booked! " + $("date").value + ", " + rangeLabel(start, start + Number($("hours").value)) + ". Your booking code is " + code + ". Save it: you need it to cancel.";
    await showSlots();
  } catch (error) {
    $("book-error").textContent = messageFor(error);
    if (error.message === "SLOT_TAKEN" || error.message === "NOT_FULL") await showSlots();
  } finally {
    button.disabled = false;
  }
});

$("cancel-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const code = $("code").value.trim();
  const phone = $("cancel-phone").value.trim();
  if (!code || !phone) {
    $("cancel-result").textContent = "Please type your booking code and mobile number.";
    return;
  }
  if (!window.confirm("Cancel this booking?")) return;
  try {
    const done = await api("/rest/v1/rpc/cancel_booking", { method: "POST", body: { p_code: code, p_phone: phone } });
    $("cancel-result").textContent = done
      ? "Your booking is cancelled."
      : "No upcoming booking matches that code and number.";
    if (done) await showSlots();
  } catch (error) {
    $("cancel-result").textContent = messageFor(error);
  }
});

async function start() {
  const today = new Date();
  const last = new Date(today.getFullYear(), today.getMonth(), today.getDate() + 14);
  $("date").value = $("date").min = dateString(today);
  $("date").max = dateString(last);
  try {
    const hubs = await api("/rest/v1/hubs?select=id,name&order=name");
    courts = await api("/rest/v1/courts?select=id,hub_id,court_name,hourly_rate&status=eq.active&order=display_order,court_number");
    $("hub").replaceChildren(...hubs.map((h) => new Option(h.name, h.id)));
    fillCourts();
    await showSlots();
  } catch (error) {
    $("page-error").textContent = "Could not load the courts. " + messageFor(error);
  }
}

start();

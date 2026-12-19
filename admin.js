"use strict";

// The sign-in is kept only while this tab is open (safer on a shared counter PC)
let token = sessionStorage.getItem("staff-token");
let listRequest = 0;

function say(text) {
  $("message").textContent = text;
}

function show() {
  $("login-section").hidden = !!token;
  $("list-section").hidden = !token;
}

function signOut(text) {
  token = null;
  sessionStorage.removeItem("staff-token");
  $("bookings").replaceChildren();
  $("waitlist").replaceChildren();
  show();
  say(text);
}

async function loadBookings() {
  const request = ++listRequest;
  try {
    const rows = await api(
      "/rest/v1/bookings?select=id,start_time,end_time,customer_name,contact_number,group_size,status,booking_source,booking_code,courts(court_name)" +
        "&booking_date=eq." + encodeURIComponent($("date").value) + "&order=start_time,court_id",
      { token },
    );
    const waiting = await api(
      "/rest/v1/waitlist?select=id,start_time,duration_hours,customer_name,contact_number,group_size,courts(court_name)" +
        "&status=eq.waiting&booking_date=eq." + encodeURIComponent($("date").value) + "&order=start_time,created_at",
      { token },
    );
    if (request !== listRequest) return;
    $("waitlist").replaceChildren(...waiting.map(waitingItem));
    $("bookings").replaceChildren(...rows.map(bookingItem));
    say(rows.length ? "" : "No bookings you can see for this day.");
  } catch (error) {
    if (error.status === 401) signOut("Please sign in again.");
    else say(error instanceof TypeError ? "No internet." : "Could not load the bookings.");
  }
}

function timeOf(b) {
  return rangeLabel(toHours(b.start_time), toHours(b.end_time));
}

function bookingItem(b) {
  const item = document.createElement("li");
  const title = document.createElement("p");
  title.textContent = timeOf(b) + " · " + b.courts.court_name + " · " + b.status.toUpperCase();
  const who = document.createElement("p");
  who.textContent =
    b.customer_name + " · " + b.contact_number + " · " + b.group_size + " player(s) · " + b.booking_source + " · " + b.booking_code;
  item.append(title, who);

  if (b.status === "confirmed") {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "button button-danger";
    button.textContent = "Cancel booking";
    button.addEventListener("click", () => cancelBooking(b));
    item.append(button);
  }
  return item;
}

function waitingItem(w) {
  const item = document.createElement("li");
  const text = document.createElement("p");
  const start = toHours(w.start_time);
  text.textContent =
    rangeLabel(start, start + Number(w.duration_hours)) + " · " + w.courts.court_name + " · " +
    w.customer_name + " · " + w.contact_number + " · " + w.group_size + " player(s)";
  const button = document.createElement("button");
  button.type = "button";
  button.className = "button";
  button.textContent = "Mark as called";
  button.addEventListener("click", async () => {
    try {
      await api("/rest/v1/waitlist?id=eq." + w.id, { method: "PATCH", token, headers: { Prefer: "return=minimal" }, body: { status: "called" } });
      await loadBookings();
    } catch (error) {
      if (error.status === 401) signOut("Please sign in again.");
      else say("Could not update. Please try again.");
    }
  });
  item.append(text, button);
  return item;
}

async function cancelBooking(b) {
  if (!window.confirm("Cancel the booking of " + b.customer_name + " at " + timeOf(b) + "?")) return;
  try {
    await api("/rest/v1/bookings?id=eq." + b.id, {
      method: "PATCH",
      token,
      headers: { Prefer: "return=minimal" },
      body: {
        status: "cancelled",
        cancelled_at: new Date().toISOString(),
        cancellation_source: "staff",
        updated_at: new Date().toISOString(),
      },
    });
    await loadBookings();
  } catch (error) {
    if (error.status === 401) signOut("Please sign in again.");
    else say("Could not cancel. Please try again.");
  }
}

$("login-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  say("Signing in…");
  try {
    const data = await api("/auth/v1/token?grant_type=password", {
      method: "POST",
      body: { email: $("email").value.trim(), password: $("password").value },
    });
    token = data.access_token;
    sessionStorage.setItem("staff-token", token);
    $("password").value = "";
    say("");
    show();
    loadBookings();
  } catch (error) {
    say(error instanceof TypeError ? "No internet." : "Could not sign in. Check your email and password.");
  }
});

$("date").value = dateString(new Date());
$("date").addEventListener("change", loadBookings);
$("refresh").addEventListener("click", loadBookings);
$("sign-out").addEventListener("click", () => signOut(""));
show();
if (token) loadBookings();

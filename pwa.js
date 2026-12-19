"use strict";
// Makes the page installable, like an app
if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => {
    navigator.serviceWorker.register("sw.js").catch(() => {
      // fine: the page still works, it just cannot be opened offline
    });
  });
}

// Chrome and Edge tell us when installing is possible; then we show our own button.
// iPhone has no such button: use Safari > Share > Add to Home Screen.
let installPrompt = null;
window.addEventListener("beforeinstallprompt", (event) => {
  event.preventDefault();
  installPrompt = event;
  $("install").hidden = false;
});
$("install").addEventListener("click", async () => {
  if (!installPrompt) return;
  installPrompt.prompt();
  await installPrompt.userChoice;
  installPrompt = null;
  $("install").hidden = true;
});

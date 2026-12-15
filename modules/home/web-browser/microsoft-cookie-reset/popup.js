import { clearReviewed, preview } from "./reset.js";

const status = document.getElementById("status");
const clear = document.getElementById("clear");
const cancel = document.getElementById("cancel");
const container = document.getElementById("container");
const domains = document.getElementById("domains");

cancel.addEventListener("click", () => window.close());
status.textContent = "Checking this container…";
container.textContent = "Not selected";

async function showPreview() {
  const review = await preview();
  if (!review) {
    status.textContent = "Open a tab in your work container first. Default and private tabs are not supported.";
    return;
  }
  container.textContent = review.name;
  for (const host of review.hosts) {
    const row = document.createElement("li");
    row.textContent = host;
    domains.append(row);
  }
  status.textContent = `Sites to reset: ${review.hosts.length} · Cookies found: ${review.count}`;
  clear.disabled = false;
  clear.addEventListener("click", async () => {
    clear.disabled = true;
    cancel.disabled = true;
    status.textContent = "Checking the selection…";
    try {
      const remaining = await clearReviewed(review);
      if (remaining === null) {
        status.textContent = "Selection changed. Nothing cleared. Reopen to review.";
      } else if (remaining) {
        status.textContent = `Matching cookies still present: ${remaining}. Close Microsoft tabs and review again.`;
      } else {
        status.textContent = "Site reset complete. Open Outlook in a new tab in this container.";
      }
    } catch {
      status.textContent = "Reset incomplete or unverified. Some data may remain. No broader cleanup was attempted.";
    } finally {
      cancel.textContent = "Close";
      cancel.disabled = false;
      cancel.focus();
    }
  }, { once: true });
}

showPreview().catch(() => {
  status.textContent = "Could not verify this container and its cookies. Nothing cleared.";
});

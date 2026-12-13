// StudyNotes front end: Entra ID sign-in (MSAL), calls to the Azure API, GA4 events.
const cfg = window.APP_CONFIG;
const $ = (id) => document.getElementById(id);

// ---------- Google Analytics 4 ----------
window.dataLayer = window.dataLayer || [];
function gtag() { dataLayer.push(arguments); }
if (cfg.gaId) {
  const s = document.createElement("script");
  s.async = true;
  s.src = `https://www.googletagmanager.com/gtag/js?id=${cfg.gaId}`;
  document.head.appendChild(s);
  gtag("js", new Date());
  gtag("config", cfg.gaId);
}

// ---------- Microsoft Entra ID ----------
const msal = new window.msal.PublicClientApplication({
  auth: {
    clientId: cfg.clientId,
    authority: `https://login.microsoftonline.com/${cfg.tenantId}`,
    redirectUri: window.location.origin + "/",
  },
  cache: { cacheLocation: "sessionStorage" },
});
const loginRequest = { scopes: [cfg.apiScope] };

async function getToken() {
  const account = msal.getAllAccounts()[0];
  try {
    return (await msal.acquireTokenSilent({ ...loginRequest, account })).accessToken;
  } catch {
    // Session expired or consent needed: go through the sign-in page again.
    await msal.acquireTokenRedirect({ ...loginRequest, account });
    throw new Error("redirecting to sign-in");
  }
}

async function api(path, options = {}) {
  const token = await getToken();
  const res = await fetch(cfg.apiBase + path, {
    ...options,
    headers: { ...(options.headers || {}), Authorization: `Bearer ${token}` },
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(body.error || `HTTP ${res.status}`);
  return body;
}

// ---------- UI ----------
function showSignedIn(account) {
  $("signed-out").hidden = !!account;
  $("app").hidden = !account;
  $("login-btn").hidden = !!account;
  $("logout-btn").hidden = !account;
  $("user-name").textContent = account ? account.name || account.username : "";
  if (account) loadNotes();
}

function escapeHtml(s) {
  return String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function details(n) {
  if (n.status !== "processed" || !n.info) return "";
  const kb = Math.round((n.size_bytes || 0) / 1024);
  const extra = n.info.pages ? `${n.info.pages} pages` : n.info.words ? `${n.info.words} words` : n.info.kind;
  return `${extra}, ${kb} KB`;
}

let currentCourse = "";
async function loadNotes() {
  $("list-msg").textContent = "Loading...";
  try {
    const q = currentCourse ? `?course=${encodeURIComponent(currentCourse)}` : "";
    const notes = await api(`/api/notes${q}`);
    $("notes").innerHTML = notes.map((n) => `
      <tr>
        <td>${escapeHtml(n.title)}</td>
        <td>${escapeHtml(n.course)}</td>
        <td>${escapeHtml(n.owner_name)}</td>
        <td><span class="badge ${n.status}">${n.status}</span></td>
        <td>${escapeHtml(details(n))}</td>
        <td class="actions">
          <button class="secondary" data-dl="${n.id}">Download</button>
          ${n.mine ? `<button class="danger" data-del="${n.id}">Delete</button>` : ""}
        </td>
      </tr>`).join("");
    $("list-msg").textContent = notes.length ? "" : "No notes yet.";
    // A note stays "pending" until the AWS Lambda has processed it.
    if (notes.some((n) => n.status === "pending")) setTimeout(loadNotes, 3000);
  } catch (e) {
    $("list-msg").textContent = `Error: ${e.message}`;
  }
}

// Redirect flow: the whole page goes to the Entra sign-in page and comes back.
$("login-btn").onclick = () => msal.loginRedirect(loginRequest);

$("logout-btn").onclick = () => msal.logoutRedirect({ postLogoutRedirectUri: window.location.origin + "/" });

$("upload-form").onsubmit = async (e) => {
  e.preventDefault();
  const form = e.target;
  const data = new FormData(form);
  $("upload-msg").textContent = "Uploading...";
  try {
    const note = await api("/api/notes", { method: "POST", body: data });
    gtag("event", "upload_note", {
      course: note.course,
      file_type: note.content_type,
    });
    $("upload-msg").textContent = `Uploaded "${note.title}". Waiting for processing...`;
    form.reset();
    loadNotes();
  } catch (err) {
    $("upload-msg").textContent = `Error: ${err.message}`;
  }
};

$("filter-form").onsubmit = (e) => {
  e.preventDefault();
  currentCourse = new FormData(e.target).get("course").trim().toUpperCase();
  gtag("event", "filter_notes", { course: currentCourse || "all" });
  loadNotes();
};

$("notes").onclick = async (e) => {
  const dl = e.target.dataset.dl;
  const del = e.target.dataset.del;
  try {
    if (dl) {
      const { url } = await api(`/api/notes/${dl}/download`);
      gtag("event", "download_note", { note_id: dl });
      window.location.href = url;
    } else if (del && confirm("Delete this note?")) {
      await api(`/api/notes/${del}`, { method: "DELETE" });
      loadNotes();
    }
  } catch (err) {
    $("list-msg").textContent = `Error: ${err.message}`;
  }
};

// On every page load: finish a sign-in that just came back from Entra ID, if any.
msal.handleRedirectPromise()
  .then((result) => {
    if (result && result.account) {
      msal.setActiveAccount(result.account);
      gtag("event", "login", { method: "entra_id" });
    }
    showSignedIn(msal.getActiveAccount() || msal.getAllAccounts()[0] || null);
  })
  .catch((err) => {
    $("signed-out").insertAdjacentHTML("beforeend", `<p class="msg">Sign-in error: ${escapeHtml(err.message)}</p>`);
  });

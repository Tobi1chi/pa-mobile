((markup, css, agent) => {
  if (document.querySelector("#pa-android-call")) return;
  const legacy = document.getElementById("start");
  if (!legacy || !document.getElementById("voice-state")) return;
  const original = document.body.firstElementChild;
  const host = document.createElement("div");
  host.id = "pa-android-call";
  host.style.cssText = "position:fixed;inset:0;z-index:10000;overflow:auto;background:#e9e6ff";
  document.body.append(host);
  const shadow = host.attachShadow({ mode: "open" });
  const styles = document.createElement("style");
  styles.textContent = css;
  const template = document.createElement("template");
  template.innerHTML = markup;
  shadow.append(styles, template.content.cloneNode(true));
  const panel = shadow.querySelector('[data-screen="Call"]');
  function size() { panel.style.setProperty("--screen-height", host.clientHeight + "px"); }
  size();
  window.addEventListener("resize", size);
  const regions = panel.querySelectorAll("[data-region]");
  const header = regions[0].querySelector('[data-part="1"]');
  const status = document.createElement("div");
  status.hidden = true;
  const transcript = regions[2];
  const tasks = regions[3];
  transcript.before(status);
  let connectedAt;
  const part = (area, index) => area.querySelector('[data-part="' + index + '"]');
  const notice = document.createElement("p");
  notice.className = "pa-notice";
  notice.hidden = true;
  notice.style.position = "relative";
  status.after(notice);
  const localInput = document.createElement("form");
  localInput.hidden = true;
  localInput.style.cssText = "display:flex;gap:8px;position:relative;margin:8px 0";
  localInput.innerHTML = '<input class="pa-field" aria-label="给她发文字" placeholder="打字…"><button type="submit" class="pa-pill dark">发送</button>';
  regions[5].after(localInput);
  localInput.addEventListener("submit", event => {
    event.preventDefault();
    const input = localInput.querySelector("input");
    const remote = document.getElementById("text");
    if (remote.disabled || !input.value.trim()) return;
    remote.value = input.value;
    document.getElementById("text-form").requestSubmit();
    input.value = "";
  });
  const connect = document.createElement("button");
  connect.className = "pa-pill dark";
  connect.textContent = "接通";
  connect.style.cssText = "position:relative;align-self:center;margin:8px 0";
  status.after(connect);
  connect.addEventListener("click", () => legacy.click());
  const mute = shadow.querySelector('[aria-label="静音"]');
  const hangup = shadow.querySelector('[aria-label="挂断"]');
  const typing = shadow.querySelector('[aria-label="改成打字"]');
  const minimize = shadow.querySelector('[aria-label="收起到后台"]');
  for (const node of [mute, hangup, typing, minimize]) node?.removeAttribute("href");
  mute?.addEventListener("click", () => document.getElementById("mute").click());
  hangup?.addEventListener("click", () => {
    document.getElementById("hangup").click();
    window.PaVoiceShell?.postMessage("pop");
  });
  minimize?.addEventListener("click", () => window.PaVoiceShell?.postMessage("minimize"));
  typing?.addEventListener("click", () => {
    localInput.hidden = !localInput.hidden;
    if (!localInput.hidden) localInput.querySelector("input").focus();
  });
  function update() {
    const mode = document.getElementById("orb").dataset.mode;
    if (document.getElementById("connection")?.dataset.state === "live") connectedAt ??= Date.now();
    const seconds = connectedAt == null ? 0 : Math.floor((Date.now() - connectedAt) / 1000);
    const elapsed = agent + " · " + [Math.floor(seconds / 60), seconds % 60].map(x => String(x).padStart(2, "0")).join(":");
    const headerText = [...header.childNodes].find(node => node.nodeType === 3 && node.textContent.trim());
    if (headerText) headerText.textContent = elapsed;
    const wording = document.getElementById("voice-state").textContent;
    const textNode = [...status.childNodes].find(node => node.nodeType === 3 && node.textContent.trim());
    if (textNode) textNode.textContent = mode === "speaking" ? agent + "在说" : wording;
    connect.hidden = legacy.disabled;
    notice.textContent = document.getElementById("notice").textContent;
    notice.hidden = !notice.textContent.trim();
    const assistant = document.querySelector("#assistant-captions > p:last-of-type:not(.placeholder)")?.textContent;
    const user = document.querySelector("#user-captions > p:last-of-type:not(.placeholder)")?.textContent;
    const userLine = part(transcript, 1);
    const assistantLine = part(transcript, 0);
    if (assistantLine) { assistantLine.textContent = assistant ?? ""; assistantLine.hidden = !assistant; }
    if (userLine) { userLine.textContent = user ?? ""; userLine.hidden = !user; }
    transcript.hidden = !assistant && !user;
    const cards = Array.from(document.querySelector("#task-list").children);
    tasks.hidden = !cards.length;
    taskRows.forEach(row => row.remove());
    taskRows = cards.slice(0, 2).map(card => {
      const running = card.querySelector("button")?.hidden === false;
      const row = (running ? pendingTask : finishedTask).cloneNode(true);
      row.children[1].textContent = card.querySelector("h3, strong")?.textContent ?? "";
      tasks.append(row);
      return row;
    });
    mute?.setAttribute("aria-pressed", document.getElementById("mute").getAttribute("aria-pressed"));
  }
  const pendingTask = part(tasks, 0);
  const finishedTask = part(tasks, 1);
  let taskRows = [pendingTask, finishedTask];
  if (original) original.setAttribute("aria-hidden", "true");
  update();
  const observer = new MutationObserver(update);
  for (const id of ["voice-state", "orb", "notice", "assistant-captions", "user-captions", "task-list", "start", "mute"]) {
    const node = document.getElementById(id);
    observer.observe(node, { subtree: true, attributes: true, childList: true, characterData: true });
  }
  window.setInterval(update, 1000);
})

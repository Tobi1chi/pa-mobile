(() => {
  "use strict";
  const surface = document.querySelector("#surface");
  const root = surface.attachShadow({ mode: "open" });
  let current;
  let threadIdentity;
  let approvalCollapsed = false;
  let soundGroup = "gentle";
  const query = (selector, parent = root) => parent?.querySelector(selector);
  const all = (selector, parent = root) => Array.from(parent?.querySelectorAll(selector) ?? []);
  const region = index => query('[data-region="' + index + '"]');
  const part = (area, index) => query(':scope > [data-part="' + index + '"]', area);
  const css = document.querySelector("#shared-css").textContent;

  function action(name, data = {}) {
    const payload = { name, ...data };
    if (window.PaMobile) window.PaMobile.postMessage(JSON.stringify(payload));
    else window.dispatchEvent(new CustomEvent("pa-action", { detail: payload }));
  }

  function newNode(tag, text, className) {
    const node = document.createElement(tag);
    if (text != null) node.textContent = text;
    if (className) node.className = className;
    return node;
  }

  function caption(node, text) {
    if (node && node.textContent !== (text ?? "")) node.textContent = text ?? "";
  }

  function messageText(node, text) {
    const fragment = document.createDocumentFragment();
    const inline = /\*\*([^*\n]+)\*\*|`([^`\n]+)`|\[([^\]\n]*)\]\([^\s)]+\)/g;
    let offset = 0;
    for (const match of (text ?? "").matchAll(inline)) {
      fragment.append(text.slice(offset, match.index));
      const [, bold, code, link] = match;
      fragment.append(bold ? newNode("strong", bold) : code ? newNode("code", code) : link);
      offset = match.index + match[0].length;
    }
    fragment.append((text ?? "").slice(offset));
    node.replaceChildren(fragment);
    return node;
  }

  function firstText(node, text) {
    if (!node) return;
    const item = Array.from(node.childNodes).find(child => child.nodeType === 3 && child.textContent.trim());
    if (item) item.textContent = text;
    else node.append(document.createTextNode(text));
  }

  function bind(node, name, data = {}) {
    if (!node) return;
    node.dataset.action = name;
    node.dataset.payload = JSON.stringify(data);
    if (node.tagName === "A") node.href = "#";
  }

  function button(label, name, data, dark = false) {
    const node = newNode("button", label, dark ? "pa-pill dark" : "pa-pill");
    node.type = "button";
    bind(node, name, data);
    return node;
  }

  function options(items, name, key, parent) {
    if (!items?.length) return;
    const row = newNode("div", null, "pa-options");
    for (const item of items) {
      row.append(button(item.label, name, { key, button: item.id }, item.primary));
    }
    parent.append(row);
  }

  function avatar(state, container = root) {
    for (const image of all("img", container)) {
      if (image.closest('[aria-label^="头像"]')) continue;
      const preset = state.look?.avatar;
      image.src = preset == null || preset === "upload"
        ? state.avatar || (image.dataset.original ??= image.src)
        : image.dataset.original ??= image.src;
      image.dataset.avatarPreset = preset ?? "";
    }
  }

  function appendBriefing(bubble, text) {
    const lines = text.split("\n").map(line => line.trim()).filter(Boolean);
    for (const line of lines) {
      const entry = /^(\d+)[.、)]\s*(.+)$/.exec(line);
      if (!entry) {
        bubble.append(messageText(newNode("div"), line));
        continue;
      }
      const row = newNode("div", null, "pa-briefing-row");
      row.append(newNode("span", entry[1]), messageText(newNode("div"), entry[2]));
      bubble.append(row);
    }
  }

  function renderMessages(state, main) {
    const identity = JSON.stringify([state.messages, state.playing]);
    if (!main || threadIdentity === identity) return;
    threadIdentity = identity;
    const oldScroll = main.scrollTop;
    const atBottom = main.scrollHeight - main.clientHeight - oldScroll < 52;
    const list = newNode("div", null, "pa-thread");
    const messages = state.messages ?? [];
    const lastBriefing = messages.map(item => item.kind).lastIndexOf("briefing");
    for (const [index, item] of messages.entries()) {
      if (item.time) list.append(newNode("div", item.time, "pa-stamp"));
      const bubble = newNode("div", null, "pa-bubble" + (item.mine ? " mine" : item.kind === "briefing" ? " briefing" : ""));
      if (item.approvalState) {
        list.append(newNode("span", item.text, "pa-result " + item.approvalState));
        continue;
      }
      if (index < lastBriefing) bubble.classList.add("earlier");
      if (item.text) {
        if (item.kind === "briefing") appendBriefing(bubble, item.text);
        else bubble.append(messageText(newNode("div"), item.text));
      }
      for (const attachment of item.attachments ?? []) {
        const label = attachment.kind === "voice" ? state.playing === attachment.id ? "暂停" : "播放语音" : attachment.name || "查看附件";
        bubble.append(button(label, "attachment", { item: item.key, id: attachment.id }));
      }
      if (item.call) bubble.append(button("接听", "openCall", { key: item.key }));
      if (item.queued) {
        bubble.classList.add("queued");
        bubble.append(newNode("div", "◷ 待发送", "pa-muted"));
      }
      list.append(bubble);
      options(item.buttons, "answer", item.key, list);
    }
    main.replaceChildren(list);
    if (atBottom) main.scrollTop = main.scrollHeight;
    else main.scrollTop = oldScroll;
  }

  function renderHome(screen, state) {
    const offline = screen === "Offline";
    const missed = screen === "Missed";
    const header = region(offline ? 1 : 2);
    const status = part(header, 1);
    firstText(screen === "Home" ? status?.firstElementChild : status, state.status);
    const greeting = region(offline ? 2 : 3);
    caption(query("h1", greeting), state.greeting);
    caption(query("p", greeting), offline ? "她暂时联系不上" : missed ? "她刚才想你了" : state.greetingDetail);
    avatar(state, header);
    const detail = region(4);
    const pending = state.approvals?.[0];
    if (screen === "Home") {
      if (!pending) approvalCollapsed = false;
      const tab = part(header, 2);
      const collapsed = Boolean(pending && approvalCollapsed);
      status.hidden = collapsed;
      tab.hidden = !collapsed;
      firstText(query("button", tab), pending ? state.approvals.length + " 件等你 · " + pending.wait.replace(/^等你\s*·?\s*/, "") : "");
      const toggle = value => {
        approvalCollapsed = value;
        renderHome(screen, state);
      };
      query("button", tab).onclick = () => toggle(false);
      const hero = query("section", detail);
      query('[data-on="onCollapse"]', hero).onclick = () => toggle(true);
      let touchY;
      hero.ontouchstart = event => { touchY = event.changedTouches[0].clientY; };
      hero.ontouchend = event => {
        if (touchY - event.changedTouches[0].clientY > 36) toggle(true);
      };
      query("main").classList.toggle("under-hero", Boolean(pending && !collapsed));
    }
    if (missed) {
      const call = state.missed;
      detail.hidden = !call;
      if (call) {
        firstText(part(detail, 2), call.time + " · 未接来电");
        caption(part(detail, 3), call.title);
        caption(part(detail, 4), "她留了句话，在下面");
        bind(query("a", detail), "startCall");
        bind(query("button", detail), "clearMissed", { key: call.key });
      }
    } else {
      detail.hidden = !pending || (screen === "Home" && approvalCollapsed);
      if (pending) {
        if (offline) {
          const card = part(detail, 1);
          const texts = all(":scope > span", card);
          caption(texts[0], pending.title);
          caption(texts[1], state.backupChannel ? '可在' + state.backupChannel + '里处理' : '连上后处理');
        } else {
          const card = query("section", detail);
          const parts = all(":scope > *", card);
          firstText(parts[3], pending.wait);
          caption(parts[4], pending.title);
          messageText(parts[5], pending.summary);
          const buttons = all('[data-on="onApprove"],[data-on="onReject"]', card);
          for (let i = 0; i < buttons.length; i++) {
            const option = pending.buttons.find(b => b.primary === (i === 0));
            const control = buttons[i];
            control.hidden = !option;
            if (option) {
              caption(control, option.label);
              control.disabled = pending.answered;
              bind(control, "answer", { key: pending.key, button: option.id });
            }
          }
        }
        bind(query("a", detail) ?? detail, "openApproval", { key: pending.key });
      }
    }
    if (offline) {
      const card = region(3);
      firstText(part(card, 2), state.offlineTime);
      caption(part(card, 3), "她在家里，手机找不到她");
      caption(part(card, 4), state.backupChannel ? '这段时间她找你改走' + state.backupChannel : '连上后会继续同步');
      const buttons = all("button", card);
      bind(buttons[0], "retry");
      bind(buttons[1], "tailscale");
    }
    renderMessages(state, query("main"));
    const thread = query(".pa-thread");
    if (missed && state.missed && thread && !query(".pa-missed-replies", thread)) {
      const replies = newNode("div", null, "pa-options pa-missed-replies");
      for (const text of ["在加班", "刚到家", "今天有点累，明天聊"]) {
        replies.append(button(text, "callReply", { key: state.missed.key, text }));
      }
      thread.append(replies);
    }
    const composer = region(6);
    let input = query("input,textarea", composer);
    if (!input) {
      input = newNode("input", null, "pa-field");
      input.classList.add("pa-composer-field");
      composer.replaceChild(input, composer.firstElementChild);
    }
    input.placeholder = "跟" + state.agent + "说点什么…";
    if (state.draft != null && input.dataset.draft !== String(state.draftNonce)) {
      input.value = state.draft;
      input.dataset.draft = String(state.draftNonce);
    }
    input.removeAttribute("readonly");
    const attach = query('[aria-label="添加图片或文件"]', composer);
    bind(attach, "attach");
    let send = query('[aria-label="发送"]', composer);
    if (!send) {
      send = button("↑", "send", {}, true);
      send.setAttribute("aria-label", "发送");
      const controls = composer.lastElementChild;
      controls.append(send);
    }
    bind(send, "send");
    const quick = all("button", composer).filter(node => /提醒我|记一下/.test(node.textContent));
    for (const control of quick) bind(control, "prefill", { text: control.textContent.includes("提醒我") ? "提醒我：" : "帮我记一下：" });
    const phone = query('[aria-label="和她通话"],[data-target="Call"],[aria-label="离线不能通话"]', composer);
    bind(phone, "startCall");
    if (offline && phone) phone.disabled = true;
    let files = query("[data-files]", composer);
    if (!files) {
      files = newNode("div", null, "pa-options");
      files.dataset.files = "";
      composer.insertBefore(files, input);
    }
    files.replaceChildren(...(state.files ?? []).map((name, index) => button(name + " ×", "removeFile", { index })));
    files.hidden = files.childElementCount === 0;
    function updateButtons() {
      const hasContent = Boolean(input.value.trim() || state.files?.length);
      const empty = query('[data-condition="empty"]', composer);
      const nonempty = query('[data-condition="hasText"]', composer);
      if (empty) empty.hidden = hasContent;
      if (nonempty) nonempty.hidden = !hasContent;
      if (!nonempty) {
        send.hidden = !hasContent;
        if (phone) phone.hidden = hasContent;
      }
      send.disabled = state.sending === true;
    }
    input.oninput = () => {
      updateButtons();
      action("draft", { text: input.value });
    };
    input.onkeydown = event => {
      if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
        event.preventDefault();
        action("send", { text: input.value });
      }
    };
    updateButtons();
  }

  function replaceSample(area, items, empty, build) {
    if (!area) return;
    area.replaceChildren(...(items?.length ? items.map(build) : [newNode("p", empty, "pa-empty")]));
  }

  function renderBoard(state) {
    const entries = state.approvals ?? [];
    caption(part(region(1), 1), (state.activeCount ?? 0) + " 件在跟，" + entries.length + " 件等你");
    const stats = all(":scope > *", region(2));
    ["在跟 " + (state.activeCount ?? 0), "等你 " + entries.length, "已处理 " + (state.completedCount ?? 0)].forEach((label, i) => caption(stats[i], label));
    const card = region(3);
    const list = newNode("div");
    card.before(list);
    card.hidden = true;
    for (const item of entries) {
      const panel = card.cloneNode(true);
      panel.hidden = false;
      panel.removeAttribute("data-region");
      const head = part(panel, 0);
      caption(head?.firstElementChild, item.title);
      caption(head?.lastElementChild, "等你");
      part(panel, 1).hidden = true;
      part(panel, 2).hidden = true;
      caption(part(panel, 3), item.summary);
      bind(panel, "openApproval", { key: item.key });
      list.append(panel);
    }
    if (!entries.length) list.append(newNode("div", "现在没有等你处理的事", "pa-empty"));
    region(4).hidden = true;
    region(5).hidden = true;
    const web = query('[data-target="back"]', region(0));
    bind(web, "openWeb");
  }

  function renderList(screen, state) {
    const events = screen === "Events";
    const rows = events ? state.events : state.log;
    const list = region(3);
    const model = list.firstElementChild?.cloneNode(true);
    caption(part(region(1), 1), events ? "今天进来 " + (rows?.length ?? 0) + " 件" : "这些没打扰你");
    if (!events) {
      const count = region(2);
      caption(part(count, 0), "今天 · " + (rows?.length ?? 0) + " 件");
      if (part(count, 1)) part(count, 1).hidden = true;
    }
    function draw(kind) {
      const filtered = kind ? rows?.filter(item => item.kind === kind) : rows;
      replaceSample(list, filtered, events ? "今天还没有收到事件" : "今天还没有活动记录", item => {
        const card = model?.cloneNode(true) ?? newNode("div", null, "pa-row");
        card.removeAttribute("data-part");
        const label = events && item.tier != null ? item.tier + " 档 · " + (item.kind === "审批" ? "等你" : ["静默完成", "定时汇报", "通知", "提醒", "紧急"][item.tier]) : "";
        const content = newNode("div");
        content.append(newNode("div", item.title), newNode("p", [label, item.detail].filter(Boolean).join(" · "), "pa-muted"));
        card.replaceChildren(content);
        if (item.key) bind(card, "detail", { key: item.key });
        return card;
      });
    }
    if (events) {
      const filter = region(2);
      filter.replaceChildren(button("全部", "filter", { kind: "" }));
      for (const kind of new Set(rows?.map(item => item.kind))) filter.append(button(kind, "filter", { kind }));
      filter.onclick = event => {
        const control = event.target.closest('[data-action="filter"]');
        if (control) draw(JSON.parse(control.dataset.payload).kind);
      };
    }
    draw("");
  }

  function renderApproval(state) {
    const sheet = region(1);
    const approval = state.approval;
    if (!approval) return;
    const title = part(sheet, 1);
    caption(query("h1", title), approval.title);
    const ribbon = all("span", title).at(-1);
    caption(ribbon, approval.wait);
    const details = part(sheet, 2);
    const [recipient, subject] = details.children;
    const lines = approval.body.split("\n");
    const metadata = [];
    const bodyLines = lines.filter(line => {
      const header = /^\s*(?:\*\*)?(致|收件人|To|主题|Subject)(?:\*\*)?\s*[:：](?:\*\*)?\s*(.+)$/i.exec(line);
      if (!header) return true;
      metadata[/主题|Subject/i.test(header[1]) ? 1 : 0] = header[2];
      return false;
    });
    for (const [i, row] of [recipient, subject].entries()) {
      row.hidden = !metadata[i];
      caption(row.lastElementChild, metadata[i]);
    }
    details.hidden = !metadata.some(Boolean);
    const body = part(sheet, 3);
    body.replaceChildren(...bodyLines.filter(line => line.trim()).map(line => messageText(newNode("div"), line)));
    body.style.whiteSpace = "pre-wrap";
    body.style.overflowY = "auto";
    part(sheet, 4).hidden = true;
    const controls = part(sheet, 5);
    const available = [...(approval.allButtons ?? approval.buttons ?? [])];
    const row = controls.firstElementChild;
    const choices = all("a,button", row);
    for (let i = 0; i < choices.length; i++) {
      const index = available.findIndex(b => b.primary === (i === 1));
      const [option] = index < 0 ? [] : available.splice(index, 1);
      const control = choices[i];
      control.hidden = approval.answered || !option;
      if (option) {
        caption(control, option.label);
        bind(control, "answer", { key: approval.key, button: option.id });
      }
    }
    bind(controls.lastElementChild, "revise", { key: approval.key });
    if (!approval.answered) options(available, "answer", approval.key, controls);
    bind(part(sheet, 0), "back");
  }

  function renderShare(state) {
    const sheet = region(2);
    const data = state.share ?? {};
    const title = part(sheet, 1);
    caption(query("span", title), "分享给" + state.agent);
    bind(query("a", title), "back");
    const preview = part(sheet, 2);
    const text = preview.lastElementChild;
    if (text?.children.length >= 2) {
      caption(text.firstElementChild, data.title);
      caption(text.lastElementChild, data.source);
    }
    const choices = all("button", part(sheet, 3));
    ["帮我记住这个。", "稍后提醒我看这个。", "帮我处理一下这个。"].forEach((phrase, index) => {
      const control = choices[index];
      bind(control, "shareIntent", { text: phrase });
      control.setAttribute("aria-pressed", "false");
      control.classList.add("pa-share-choice");
      control.onclick = () => {
        for (const choice of choices) {
          const selected = choice === control;
          choice.setAttribute("aria-pressed", String(selected));
        }
      };
    });
    const note = part(sheet, 4);
    const original = note.lastElementChild;
    const input = newNode("textarea", null, "pa-field");
    input.placeholder = "补充一句…";
    input.id = "share-note";
    original?.replaceWith(input);
    const submit = part(sheet, 5);
    caption(submit, "发送");
    bind(submit, "shareSend");
  }

  function renderLock(state) {
    const date = region(3);
    caption(part(date, 0), state.date);
    caption(part(date, 1), state.time);
    region(2).hidden = true;
    const notifications = region(4);
    const approval = part(notifications, 0);
    const quiet = part(notifications, 1);
    const pending = state.lockApproval;
    approval.hidden = !pending;
    if (pending) {
      const [head, summary, controls] = all(":scope > div", approval);
      const labels = all(":scope > span", head);
      caption(labels[0], state.agent);
      caption(labels[2], pending.wait);
      const description = all(":scope > span", summary);
      caption(description[0], pending.title);
      caption(description[1], pending.summary);
      caption(description[2], pending.body.split("\n").slice(1, 3).join(" "));
      for (const [i, control] of all("button", controls).entries()) {
        const chosen = pending.buttons.find(b => b.primary === (i === 0));
        control.hidden = !chosen;
        if (chosen) {
          firstText(control, chosen.label);
          bind(control, "answer", { key: pending.key, button: chosen.id });
        }
      }
      bind(query("a", controls), "openApproval", { key: pending.key });
    }
    quiet.hidden = !state.lockNotice;
    if (state.lockNotice) {
      const spans = all("span", quiet);
      caption(spans[1], state.lockNotice.title);
      caption(spans[2], state.lockNotice.detail);
    }
    firstText(part(region(6), 1), "返回");
    bind(part(region(6), 1), "back");
    avatar(state);
  }

  function renderPair(state) {
    const camera = region(1);
    const trigger = button("开始扫码", "scan", {}, true);
    trigger.style.cssText += ";position:absolute;inset:0;margin:auto;width:120px;height:40px;z-index:3";
    camera.append(trigger);
    const rows = region(3);
    const network = part(rows, 0);
    if (network) caption(all("div", network).at(-1), "连接家里的主机");
    bind(query("button", rows), "scan");
    bind(region(5), "pairManual");
    if (state.pairError) {
      const warning = newNode("p", state.pairError, "pa-muted");
      region(5).before(warning);
    }
  }

  function renderMeet(state) {
    caption(region(2), "已连上家里的主机");
    caption(query("h1", region(4)), "你好，我是" + state.agent);
    const rows = region(6);
    bind(part(rows, 0), "notificationPermission");
    bind(part(rows, 1), "callPermission");
    bind(part(rows, 2), "batterySettings");
    bind(region(8), "finishMeet");
    avatar(state);
  }

  function renderMenu(state) {
    const sheet = region(1);
    const identity = part(sheet, 1);
    const name = all("div", identity).find(node => node.textContent.trim() === "猫猫");
    caption(name, state.agent);
    const meta = all("div", identity).find(node => node.textContent.trim() === "在线 · 家里的 Mac");
    caption(meta, state.status);
    const duration = all("div", identity).find(node => node.textContent.trim() === "陪你第 46 天");
    if (duration) duration.hidden = true;
    for (const card of all("a", part(sheet, 2))) {
      const secondary = card.lastElementChild;
      if (secondary?.tagName === "SPAN") {
        const key = card.dataset.target;
        if (key === "Board") caption(secondary, (state.approvals?.length ?? 0) + " 件等你");
        if (key === "Log") caption(secondary, (state.log?.length ?? 0) + " 条活动");
        if (key === "Events") caption(secondary, (state.events?.length ?? 0) + " 条今天的事件");
      }
    }
    caption(part(sheet, 3).children[2], state.connection);
    avatar(state);
  }

  function renderSettings(state) {
    const quiet = region(2);
    const frequency = region(4);
    const rows = region(5);
    bind(part(quiet, 0), "quietHours");
    bind(part(quiet, 1), "meetingQuiet");
    caption(part(quiet, 0).lastElementChild, "在主机上设置");
    const meetingToggle = query('[role="switch"]', part(quiet, 1));
    if (meetingToggle) meetingToggle.hidden = true;
    const call = part(region(3), 0);
    bind(call, "toggleCall");
    call.setAttribute("aria-pressed", String(state.settings?.call === true));
    const callToggle = call.lastElementChild;
    if (callToggle) {
      callToggle.style.background = state.settings?.call ? "#15161E" : "#E6E6EE";
      if (callToggle.lastElementChild) callToggle.lastElementChild.style.left = state.settings?.call ? "auto" : "2px";
    }
    const tabs = part(frequency, 1);
    all(":scope > *", tabs).forEach((control, index) => {
      bind(control, "frequency", { index });
      const selected = index === (state.settings?.frequency ?? 2);
      control.setAttribute("aria-checked", String(selected));
      control.style.background = selected ? "#fff" : "transparent";
      control.style.boxShadow = selected ? "0 1px 3px #14142829" : "none";
    });
    const pause = part(frequency, 3);
    setSwitch(query('[role="switch"]', pause), state.settings?.paused === true);
    bind(pause, "pauseCalls");
    bind(part(rows, 0), "briefingSettings");
    bind(part(rows, 1), "backupSettings");
    for (const row of rows.children) caption(row.lastElementChild, "在主机上设置");
    bind(query("button", region(3)), "callPermission");
    const preview = button("查看通知预览", "navigate", { screen: "Lock" });
    preview.style.alignSelf = "center";
    rows.after(preview);
  }

  function renderIncoming(screen, state) {
    const urgent = screen === "Urgent";
    const call = state.call ?? {};
    const controls = region(urgent ? 6 : 7);
    bind(query("a", part(controls, 0)), "declineCall", { key: call.key });
    bind(query("a", part(controls, 1)), "acceptCall", { key: call.key });
    avatar(state);
    if (!urgent) {
      caption(region(3), state.agent);
      const opener = part(region(2), 3);
      caption(opener, call.opener || "在干嘛呢");
      opener.title = opener.textContent;
      const questions = call.questions?.length ? call.questions : ["今天累不累？", "晚饭吃了没？"];
      all(":scope > span", part(region(5), 0)).forEach((bubble, index) => {
        firstText(bubble, questions[index]);
        bubble.hidden = !questions[index];
      });
      for (const reply of all("a", region(8))) bind(reply, "callReply", { key: call.key, text: reply.textContent.trim() });
      return;
    }
    firstText(region(0), "急事 · " + state.agent + "来电");
    caption(region(2), call.title);
    caption(region(3), call.summary);
    const details = region(4);
    const preview = call.urgentDetail ?? call.details;
    const lines = preview?.split("\n").filter(line => line.trim()) ?? [];
    const firstLine = part(details, 1);
    messageText(firstLine, lines.shift());
    firstLine.hidden = !firstLine.textContent;
    const tiles = part(details, 2);
    const example = tiles.firstElementChild;
    tiles.replaceChildren();
    for (const line of lines) {
      const tile = example.cloneNode(true);
      const [title, ...rest] = line.split(" · ");
      messageText(tile.firstElementChild, title);
      messageText(tile.lastElementChild, rest.join(" · "));
      tile.lastElementChild.hidden = !rest.length;
      tiles.append(tile);
    }
    options(call.buttons, "answer", call.key, tiles);
    details.hidden = !tiles.childElementCount && firstLine.hidden;
  }

  function setSwitch(control, enabled) {
    if (!control) return;
    control.setAttribute("aria-checked", String(enabled));
    control.style.background = enabled ? "#15161E" : "#E2E2EA";
    const dot = control.firstElementChild;
    if (dot) { dot.style.left = enabled ? "auto" : "3px"; dot.style.right = enabled ? "3px" : "auto"; }
  }

  function renderSetHome(state) {
    const look = ["浅色", "深色", "跟随系统"][state.look?.display ?? 2];
    const extension = state.extension;
    for (const [area, index, value] of [[2, 0, ""], [2, 1, ""], [2, 2, look], [3, 0, state.connection], [3, 1, extension?.port ? "OpenRayneo" : "未连接"], [4, 0, ""], [4, 1, ""]]) {
      const row = part(region(area), index);
      const spans = all(":scope > span", row);
      caption(spans[2], value);
      if (spans[2]) spans[2].hidden = !value;
    }
    bind(part(region(4), 0), "openWeb");
    bind(part(region(4), 1), "aboutApp");
  }

  function renderExtension(state, detail) {
    const {port, status} = state.extension ?? {};
    const battery = status?.batteryPercent;
    const label = !port ? "未配对" : !status ? "OpenRayneo 未运行或配对已失效" : status.glassesConnected ? "眼镜已连接" : "眼镜未连接";
    if (!detail) {
      caption(region(2), port ? "已配对" : "可连接");
      const row = part(region(3), 0);
      firstText(row.children[1].lastElementChild, label + (battery == null ? "" : " · " + battery + "%"));
      const toggle = query('[role="switch"]', row);
      toggle.hidden = !status;
      setSwitch(toggle, status?.enabled === true);
      bind(toggle, "rayneoToggle");
      if (!port) bind(row, "rayneoScan");
      const scan = part(region(5), 0);
      caption(scan.children[2], "");
      bind(scan, "rayneoScan");
      bind(part(region(5), 1), "rayneoAddress");
      return;
    }
    caption(part(region(1), 1), label);
    const summary = part(region(2), 1);
    firstText(summary.children[0], battery == null ? "电量未知" : "电量 " + battery + "%");
    caption(summary.children[1], port ? "127.0.0.1:" + port : "");
    bind(part(region(2), 2), "rayneoDisconnect");
    ["displayText", "notifications", "voiceCommands", "displaySettings", "camera"].forEach((permission, i) => {
      const row = part(region(4), i);
      const toggle = query('[role="switch"]', row);
      const supported = status?.capabilities?.[permission] === true;
      setSwitch(toggle, status?.permissions?.[permission] === true);
      toggle.setAttribute("aria-disabled", String(!supported));
      if (supported) bind(row, "rayneoPermission", { permission });
    });
    [4, 3, 2, 1].forEach((tier, i) => {
      const control = part(region(6), i);
      const active = status?.tiers?.includes(tier) === true;
      control.setAttribute("aria-pressed", String(active));
      control.disabled = !status;
      if (query("svg", control)) query("svg", control).hidden = !active;
      if (!active) { control.style.background = "#F0F0F5"; control.style.color = "#4A4B5A"; }
      else { control.style.background = ["#FDE7E4", "#FFE9CC", "#E8EAFF", "#E2F5E9"][i]; control.style.color = ["#C23A2B", "#8A4B00", "#3E4BD0", "#1B7A43"][i]; }
      bind(control, "rayneoTier", { tier });
    });
  }

  function selectControl(control, active, attribute = "aria-pressed") {
    control.setAttribute(attribute, String(active));
    control.classList.toggle("pa-selected", active);
  }

  function renderLook(state) {
    const profile = region(2);
    const name = part(profile, 2);
    firstText(name.firstElementChild, state.agent);
    caption(name.lastElementChild, state.status);
    bind(name, "editName");
    bind(part(profile, 1), "editAvatar");
    const look = state.look ?? {};
    all("button", part(region(3), 1)).forEach((control, i) => {
      if (i === 3) bind(control, "editAvatar");
      else {
        selectControl(control, String(i) === (look.avatar ?? "0"));
        bind(control, "lookPreference", { key: "avatar", value: String(i) });
      }
    });
    all("button", part(region(3), 3)).forEach((control, i) => {
      selectControl(control, String(i) === look.theme);
      bind(control, "lookPreference", { key: "theme", value: String(i) });
    });
    all('[role="radio"]', part(region(4), 1)).forEach((control, i) => {
      selectControl(control, String(i) === look.display, "aria-checked");
      bind(control, "lookPreference", { key: "display", value: String(i) });
    });
    all("button", part(region(4), 3)).forEach((control, i) => {
      selectControl(control, String(i) === look.icon);
      bind(control, "lookPreference", { key: "icon", value: String(i) });
    });
    avatar(state);
  }

  function renderSound(state) {
    const groups = ["4", "gentle", "3", "2"];
    const groupNames = ["紧急来电", "主动来点", "提醒", "通知"];
    const defaults = ["alarm", "chime", "bell", "silent"];
    const choices = { alarm: "警报", chime: "风铃", bell: "叮咚", xylophone: "木琴轻敲", purr: "猫咪呼噜", silent: "不响" };
    const sounds = state.sound ?? {};
    const selection = region(3);
    function draw() {
      const index = groups.indexOf(soundGroup);
      const active = sounds[soundGroup] ?? defaults[index];
      caption(part(selection, 0).lastElementChild, groupNames[index]);
      const options = soundGroup === "gentle" ? ["chime", "xylophone", "purr"] : [defaults[index], "chime", "xylophone", "purr", "silent"];
      all("[data-tone]", selection).forEach(row => row.remove());
      const custom = part(selection, 4);
      for (const tone of new Set(options)) {
        const row = newNode("div", null, "pa-sound-option");
        row.dataset.tone = tone;
        row.setAttribute("role", "radio");
        row.setAttribute("aria-checked", String(active === tone));
        row.append(button("▶", "previewTone", { tone }), newNode("span", choices[tone]));
        if (active === tone) row.append(newNode("span", "✓"));
        bind(row, "soundPreference", {key: soundGroup, value: tone});
        custom.before(row);
      }
      for (const [i, control] of all("button", custom).entries()) bind(control, "systemSound", {record: i === 1});
    }
    for (const row of all('[role="radio"]', selection)) row.remove();
    groups.forEach((group, i) => {
      const row = part(region(2), i);
      const fields = all(":scope > span", row);
      caption(fields[1], choices[sounds[group] ?? defaults[i]]);
      bind(query("button", row), "previewTone", { tone: sounds[group] ?? defaults[i] });
      row.onclick = event => {
        if (event.target.closest("button")) return;
        event.preventDefault();
        event.stopPropagation();
        soundGroup = group;
        draw();
      };
    });
    ["vibrate", "quietVibrate"].forEach((key, i) => {
      const row = part(region(4), i);
      setSwitch(query('[role="switch"]', row), sounds[key] === "true" || (key === "vibrate" && sounds[key] == null));
      bind(row, "soundPreference", { key, value: String(!(sounds[key] === "true" || (key === "vibrate" && sounds[key] == null))) });
    });
    draw();
  }

  const supportsLiveUpdates = new Set(["Home", "Offline", "Missed"]);
  const renderers = {
    Home: renderHome, Offline: renderHome, Missed: renderHome,
    Board: (_, state) => renderBoard(state),
    Events: renderList, Log: renderList,
    Approval: (_, state) => renderApproval(state),
    Share: (_, state) => renderShare(state),
    Pair: (_, state) => renderPair(state),
    Lock: (_, state) => renderLock(state),
    Meet: (_, state) => renderMeet(state),
    Menu: (_, state) => renderMenu(state),
    Settings: (_, state) => renderSettings(state),
    Urgent: renderIncoming, MissYou: renderIncoming,
    SetHome: (_, state) => renderSetHome(state),
    SetLook: (_, state) => renderLook(state),
    SetSound: (_, state) => renderSound(state),
    SetExt: (_, state) => renderExtension(state, false),
    SetRayneo: (_, state) => renderExtension(state, true),
  };

  window.paRender = (screen, state) => {
    const template = document.getElementById("panel-" + screen);
    if (!template) return;
    if (screen === current && screen === "Share") return;
    if (screen !== current || !supportsLiveUpdates.has(screen)) {
      current = screen;
      threadIdentity = null;
      const style = newNode("style", css);
      root.replaceChildren(style, template.content.cloneNode(true));
    }
    renderers[screen]?.(screen, state);
    const panel = query("[data-screen]");
    const appearance = state.look ?? {};
    panel.dataset.largeText = String((state.fontScale ?? 1) > 1.05);
    panel.dataset.theme = appearance.theme ?? "0";
    panel.dataset.dark = String(appearance.display === "1" || appearance.display !== "0" && state.systemDark === true);
    const scale = document.documentElement.clientWidth / 390;
    const available = document.documentElement.clientHeight / scale;
    panel.style.setProperty("--screen-height", Math.max(available, supportsLiveUpdates.has(screen) ? 650 : 780) + "px");
    surface.style.zoom = scale;
  };
  window.addEventListener("resize", () => {
    if (!current) return;
    const panel = query("[data-screen]");
    const scale = document.documentElement.clientWidth / 390;
    surface.style.zoom = scale;
    panel.style.setProperty("--screen-height", Math.max(document.documentElement.clientHeight / scale, 650) + "px");
  });

  root.addEventListener("click", event => {
    const control = event.target.closest("[data-action],[data-target],a");
    if (!control) return;
    event.preventDefault();
    const name = control.dataset.action;
    if (name === "filter") return;
    if (name) {
      const args = JSON.parse(control.dataset.payload ?? "{}");
      if (name === "send") args.text = query("input,textarea")?.value ?? "";
      if (name === "shareSend") args.note = query("#share-note")?.value ?? "";
      if (name === "prefill") {
        const input = query("input,textarea");
        if (input) {
          input.value = args.text;
          input.focus();
          input.dispatchEvent(new Event("input"));
        }
        return;
      }
      action(name, args);
    } else if (control.dataset.target) {
      action("navigate", { screen: control.getAttribute("aria-label") === "返回" ? "back" : control.dataset.target });
    }
  });
})();

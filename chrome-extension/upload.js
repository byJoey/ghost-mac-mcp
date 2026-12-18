// 由扩展注入目标文档的隔离环境。网页在最后一次校验通过前拿不到文件或字节。
function prepareFileInput({ upload_id, selector, files }, expectedURL) {
  let input, previous, timer;
  function checkTarget() {
    if (window !== window.top || !['http:', 'https:'].includes(location.protocol) || location.href !== expectedURL) {
      return 'pageNavigated';
    }
    let matches;
    try { matches = document.querySelectorAll(selector); } catch { return 'pageInvalidSelector'; }
    if (!matches.length) return 'pageMissing';
    if (matches.length !== 1) return 'pageAmbiguous';
    const el = matches[0];
    if (!(el instanceof HTMLInputElement) || el.type !== 'file' || el.webkitdirectory) return 'uploadNotFile';
    if (el.matches(':disabled') || el.closest('[inert],[aria-disabled="true"]')) return 'uploadDisabled';
    if (!el.multiple && files.length > 1) return 'uploadMultiple';
    // 上传过程中不能覆盖用户刚换的附件，也不能把文件交给新渲染的同名控件。
    if (input && (input !== el || previous.length !== el.files.length ||
        previous.some((file, i) => file !== el.files[i]))) return 'uploadChanged';
    input = el;
    previous = Array.from(el.files);
  }

  const problem = checkTarget();
  if (problem) return { error: problem };
  const parts = files.map(() => []);
  const received = files.map(() => 0);
  function dispose() {
    clearTimeout(timer);
    chrome.runtime.onMessage.removeListener(receive);
    parts.length = 0;
  }

  function append({ index, offset, data }) {
    const maxBytes = 512 * 1024;
    if (!Number.isInteger(index) || !files[index] || offset !== received[index] ||
        typeof data !== 'string' || !data || data.length > 4 * Math.ceil(maxBytes / 3)) return { error: 'uploadIncomplete' };
    const raw = atob(data);
    if (!raw.length || raw.length > maxBytes || offset + raw.length > files[index].size) {
      return { error: 'uploadIncomplete' };
    }
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    // 直接拼接 Blob，避免在提交时再复制一遍整个大文件。
    parts[index].push(new Blob([bytes]));
    received[index] += bytes.length;
    clearTimeout(timer);
    timer = setTimeout(dispose, 30000);
    return { ok: true };
  }

  function commit() {
    if (files.some((file, i) => file.size !== received[i])) return { error: 'uploadIncomplete' };
    const error = checkTarget();
    if (error) return { error };
    const transfer = new DataTransfer();
    files.forEach(({ name, type, lastModified }, i) => {
      transfer.items.add(new File(parts[i], name, { type, lastModified }));
    });
    if (transfer.files.length !== files.length) return { error: 'uploadIncomplete' };
    input.files = transfer.files;
    const selected = Array.from(input.files, ({ name, size, type }) => ({ name, size, type }));
    if (selected.length !== files.length || selected.some((file, i) =>
      file.size !== files[i].size || file.name !== files[i].name)) return { error: 'uploadIncomplete' };
    // 有的网站在 change 里立即提交并清空控件，不能以处理完事件后的空值判定失败重试。
    input.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
    return { ok: true, files: selected };
  }

  function receive(message, sender, respond) {
    if (sender.id !== chrome.runtime.id || message?.upload_id !== upload_id) return;
    let reply;
    try {
      if (message.phase === 'abort') reply = { ok: true };
      else if (location.href !== expectedURL) reply = { error: 'pageNavigated' };
      else if (message.phase === 'chunk') reply = append(message);
      else if (message.phase === 'commit') reply = commit();
      else reply = { error: 'uploadIncomplete' };
    } catch {
      reply = { error: 'uploadIncomplete' };
    }
    if (message.phase !== 'chunk' || reply.error) dispose();
    respond(reply);
  }
  chrome.runtime.onMessage.addListener(receive);
  timer = setTimeout(dispose, 30000);
  return { ok: true };
}

// 服务进程每块都会发新请求。只保留目标文档和临时传输 ID，不写入扩展存储。
const uploads = new Map();
function discardUpload(id) {
  const entry = uploads.get(id);
  if (!entry) return;
  clearTimeout(entry.timer);
  uploads.delete(id);
  chrome.tabs.sendMessage(entry.tabId, { phase: 'abort', upload_id: id }, { documentId: entry.documentId }).catch(() => {});
}

function discardUploads(tabId) {
  for (const [id, entry] of uploads) {
    if (tabId === undefined || entry.tabId === tabId) discardUpload(id);
  }
}

async function handleUpload(params, guard) {
  const { phase, upload_id: id } = params;
  requireText(id, 'upload_id');
  if (phase === 'abort') {
    discardUpload(id);
    return { ok: true };
  }
  let entry = uploads.get(id);
  if (phase === 'begin') {
    const { tab_id: tabId, document_id: documentId, selector, files } = params;
    if (!validId(tabId)) throw new ExtensionError('invalidTabID');
    requireText(documentId, 'document_id');
    requireText(selector, 'selector');
    if (!Array.isArray(files) || !files.length || files.length > 16 || files.some(f =>
      !f || typeof f.name !== 'string' || !f.name || f.name.includes('/') || !Number.isSafeInteger(f.size) ||
      f.size < 0 || typeof f.type !== 'string' || !Number.isFinite(f.lastModified)) ||
      files.reduce((sum, f) => sum + f.size, 0) > 512 * 1024 * 1024) throw new ExtensionError('uploadIncomplete');
    if (entry || [...uploads.values()].some(item => item.tabId === tabId)) throw new ExtensionError('uploadBusy');
    const tab = await chrome.tabs.get(tabId);
    checkURL(tab.url);
    if (tab.pendingUrl) throw new ExtensionError('navigating');
    guard();
    const [frame] = await chrome.scripting.executeScript({
      target: { tabId, documentIds: [documentId] }, world: 'ISOLATED', func: prepareFileInput,
      args: [{ upload_id: id, selector, files }, tab.url]
    }).catch(error => {
      if (/no (?:frame|document)|document (?:not found|with id)/i.test(error.message)) throw new ExtensionError('pageNavigated');
      throw error;
    });
    if (frame?.documentId !== documentId || frame.frameId !== 0) throw new ExtensionError('pageNavigated');
    if (frame.result?.error) throw new ExtensionError(frame.result.error);
    if (!frame.result?.ok) throw new ExtensionError('noResult');
    entry = { tabId, documentId, url: tab.url };
    uploads.set(id, entry);
  }
  if (!entry) throw new ExtensionError('uploadExpired');
  const { tabId, documentId } = entry;
  try {
    if (phase === 'commit') {
      const tab = await chrome.tabs.get(tabId);
      if (tab.url !== entry.url || tab.pendingUrl) throw new ExtensionError('pageNavigated');
    }
    guard();
    if (uploads.get(id) !== entry) throw new ExtensionError('uploadExpired');
    clearTimeout(entry.timer);
    if (phase === 'commit') uploads.delete(id);
    else entry.timer = setTimeout(() => discardUpload(id), 30000);
    if (phase === 'begin') return { ok: true };
    if (phase !== 'chunk' && phase !== 'commit') throw new ExtensionError('uploadIncomplete');
    const packet = { phase, upload_id: id };
    if (phase === 'chunk') Object.assign(packet, { index: params.index, offset: params.offset, data: params.data });
    const reply = await chrome.tabs.sendMessage(tabId, packet, { documentId }).catch(() => {
      throw new ExtensionError(phase === 'commit' ? 'noResult' : 'uploadExpired');
    });
    if (!reply?.ok) throw new ExtensionError(reply?.error || 'noResult');
    return { tab_id: tabId, ...reply };
  } catch (error) {
    discardUpload(id);
    throw error;
  }
}

// executeScript 只复制函数本身，不能依赖扩展或网页的全局辅助函数。
function inspectOrEdit(action, options, expectedURL) {
  if (!['http:', 'https:'].includes(location.protocol) || location.href !== expectedURL) {
    return { error: 'pageNavigated' };
  }

  // UTF-16 截断到半个代理对时，宿主的 JSON 解码会拒收整条回复。
  function excerpt(value, limit) {
    if (value.length <= limit) return value;
    return Array.from(value.slice(0, limit * 2)).slice(0, limit).join('');
  }

  function visible(el) {
    const rect = el.getBoundingClientRect();
    return rect.width >= 2 && rect.height >= 2 &&
      el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true });
  }

  function label(el) {
    return (el.innerText || el.getAttribute('aria-label') ||
      (el.matches('input[type="submit"], input[type="button"]') && el.value) ||
      el.getAttribute('placeholder') || el.getAttribute('name') || '').trim();
  }

  // 同一个网页可能有多个同名控件，返回的选择器必须能单独定位当前控件。
  function uniqueSelector(el) {
    const parts = [];
    for (let node = el; node; node = node.parentElement) {
      if (node.id && node.id.length <= 128) {
        const id = `#${CSS.escape(node.id)}`;
        if (document.querySelectorAll(id).length === 1) return [id, ...parts].join(' > ');
      }
      let index = 1;
      for (let prev = node.previousElementSibling; prev; prev = prev.previousElementSibling) {
        if (prev.localName === node.localName) index++;
      }
      parts.unshift(`${CSS.escape(node.localName)}:nth-of-type(${index})`);
    }
    return parts.join(' > ');
  }

  if (action === 'read_page') {
    const text = excerpt((document.body?.innerText || '').trim(), options.max_chars);
    const interactive = [];
    for (const el of document.querySelectorAll('a,button,input,textarea,select,[role="button"],[role="tab"],[role="menuitem"]')) {
      if (!visible(el)) continue;
      interactive.push({ tag: el.localName, selector: uniqueSelector(el), text: excerpt(label(el), 80) });
      if (interactive.length === 60) break;
    }
    // 自绘上传按钮往往把真正的 input 隐藏在页面末尾，不占用前 60 个可见控件的名额。
    const file_inputs = [];
    for (const el of document.querySelectorAll('input[type="file"]')) {
      file_inputs.push({ selector: uniqueSelector(el), text: excerpt(el.labels?.[0]?.innerText || label(el), 80),
        accept: excerpt(el.accept, 256), multiple: el.multiple, directory: el.webkitdirectory,
        hidden: !visible(el), disabled: el.matches(':disabled') || !!el.closest('[inert],[aria-disabled="true"]') });
      if (file_inputs.length === 60) break;
    }
    return { title: document.title, url: location.href, text, interactive, file_inputs };
  }

  let matches;
  if (options.selector) {
    try {
      matches = document.querySelectorAll(options.selector);
    } catch {
      return { error: 'pageInvalidSelector' };
    }
  } else {
    const needle = options.text.trim().toLowerCase();
    const candidates = document.querySelectorAll('a,button,input[type="submit"],input[type="button"],[role="button"],[role="tab"],[role="menuitem"]');
    matches = Array.from(candidates).filter(el => visible(el) && label(el).toLowerCase() === needle);
  }
  if (!matches.length) return { error: 'pageMissing' };
  if (matches.length !== 1) return { error: 'pageAmbiguous' };
  const el = matches[0];
  if (!visible(el) || el.matches(':disabled') || el.closest('[inert],[aria-disabled="true"]')) {
    return { error: 'pageDisabled' };
  }
  if (action === 'click') {
    if (typeof el.click !== 'function') return { error: 'pageNotClickable' };
    const text = excerpt(label(el), 80);
    el.click();
    return { ok: true, tag: el.localName, text };
  }

  if (!el.matches('input,textarea') || el.readOnly ||
      ['hidden', 'file', 'button', 'image', 'reset', 'submit', 'radio', 'checkbox'].includes(el.type)) {
    return { error: 'pageNotEditable' };
  }
  // 先在未挂载的同类元素校验，避免浏览器把不支持的值直接改成空串。
  const probe = el.cloneNode(false);
  probe.value = options.value;
  if (probe.value !== options.value) return { error: 'pageRejectedValue' };
  const proto = el.localName === 'textarea' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, options.value);
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
  return { ok: true, selector: options.selector, length: options.value.length };
}

async function evaluateInPage(expression, expectedURL) {
  if (!['http:', 'https:'].includes(location.protocol) || location.href !== expectedURL) {
    return { error: 'pageNavigated' };
  }
  try {
    let run;
    try {
      run = new Function(`return (${expression})`);
    } catch (error) {
      if (!(error instanceof SyntaxError)) throw error;
      run = new Function(expression);
    }
    // 只有编译失败时能换语法。运行后再抛错不能重试，前面的操作可能已经生效。
    const value = await run();
    return { value: value ?? null };
  } catch (error) {
    return { error: 'pageEvalError', detail: String(error?.message || error || '') };
  }
}

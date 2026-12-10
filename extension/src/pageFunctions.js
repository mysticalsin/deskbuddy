// Functions that run inside web pages through Runtime.evaluate or
// Runtime.callFunctionOn. Chrome receives their source text (fn.toString()),
// so every function here must be completely self-contained: no imports, no
// references to anything outside its own body. They are plain functions so
// the tests can call them directly against small fake DOM objects.

// Main world. Installs one MutationObserver per document and reports how long
// the DOM has been quiet. The extension polls this with its own timer because
// page timers are throttled in background tabs.
export function quietProbeInPage() {
  const probeKey = Symbol.for('deskbuddy.quiet');
  let probe = window[probeKey];
  if (!probe) {
    probe = { lastMutationAt: performance.now() };
    try {
      const mutationObserver = new MutationObserver(() => {
        probe.lastMutationAt = performance.now();
      });
      mutationObserver.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
    } catch (observerError) {
      // A document without a root still reports readiness below.
    }
    Object.defineProperty(window, probeKey, { value: probe, configurable: true });
  }
  return { idleMs: Math.round(performance.now() - probe.lastMutationAt), ready: document.readyState === 'complete' };
}

// Main world, `this` = the element behind a ref. Scrolls it to the centre and
// hit-tests its boxes so the click lands on the element and not on a banner.
export function clickTargetInPage() {
  function composedParent(node) {
    if (node.parentNode) return node.parentNode;
    if (node.host) return node.host;
    return null;
  }
  function composedContains(ancestor, node) {
    for (let current = node; current; current = composedParent(current)) {
      if (current === ancestor) return true;
    }
    return false;
  }
  function deepElementFromPoint(pointX, pointY) {
    let hitElement = document.elementFromPoint(pointX, pointY);
    while (hitElement && hitElement.shadowRoot) {
      const innerHit = hitElement.shadowRoot.elementFromPoint(pointX, pointY);
      if (!innerHit || innerHit === hitElement) break;
      hitElement = innerHit;
    }
    return hitElement;
  }
  function describeLayer(hitElement) {
    const layer = hitElement.closest('dialog,[role=dialog],[role=alertdialog],[aria-modal=true]') || hitElement;
    const role = layer.getAttribute('role') || (layer.tagName === 'DIALOG' ? 'dialog' : layer.tagName.toLowerCase());
    const name = (layer.getAttribute('aria-label') || layer.innerText || layer.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 60);
    return { role, name };
  }

  let element = this;
  if (!element || !element.isConnected) return { error: 'gone' };
  if (element.nodeType !== 1) element = element.parentElement;
  if (!element) return { error: 'gone' };

  // Custom checkboxes and radios often hide the real input and draw the label.
  const isToggleInput = element.tagName === 'INPUT' && (element.type === 'checkbox' || element.type === 'radio');
  if (isToggleInput) {
    const toggleBox = element.getBoundingClientRect();
    const toggleStyle = getComputedStyle(element);
    const toggleLooksHidden = toggleBox.width * toggleBox.height < 4 || toggleStyle.opacity === '0' || toggleStyle.visibility === 'hidden';
    const toggleLabel = (element.labels && element.labels[0]) || element.closest('label');
    if (toggleLooksHidden && toggleLabel) element = toggleLabel;
  }

  if (element.disabled === true || element.getAttribute('aria-disabled') === 'true') return { error: 'notClickable' };

  element.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
  const viewportWidth = window.innerWidth;
  const viewportHeight = window.innerHeight;
  if (!viewportWidth || !viewportHeight) return { error: 'noArea' };

  const elementStyle = getComputedStyle(element);
  if (elementStyle.visibility === 'hidden' || elementStyle.display === 'none') return { error: 'invisible' };
  const clientRects = Array.from(element.getClientRects()).filter((rect) => rect.width > 0 && rect.height > 0);
  if (clientRects.length === 0) return { error: 'invisible' };

  const labelsOfElement = element.labels ? Array.from(element.labels) : [];
  let firstCoveringElement = null;
  let anyRectInViewport = false;
  for (const rect of clientRects) {
    const centerX = rect.left + rect.width / 2;
    const centerY = rect.top + rect.height / 2;
    if (centerX < 0 || centerY < 0 || centerX >= viewportWidth || centerY >= viewportHeight) continue;
    anyRectInViewport = true;
    const hitElement = deepElementFromPoint(centerX, centerY);
    if (!hitElement) continue;
    const hitIsTarget = composedContains(element, hitElement) || labelsOfElement.some((label) => composedContains(label, hitElement));
    if (hitIsTarget) return { x: Math.round(centerX), y: Math.round(centerY) };
    if (!firstCoveringElement) firstCoveringElement = hitElement;
  }

  if (!anyRectInViewport) {
    const firstRect = clientRects[0];
    if (firstRect.right + window.scrollX <= 0 || firstRect.bottom + window.scrollY <= 0) return { error: 'outsidePage' };
    return {
      error: 'offScreen',
      detail: `its box starts at ${Math.round(firstRect.left)},${Math.round(firstRect.top)} and the viewport is ${viewportWidth}x${viewportHeight}`,
    };
  }
  if (firstCoveringElement) return { obscured: describeLayer(firstCoveringElement) };
  return { error: 'notClickable' };
}

// Main world, `this` = an obscured element. Finds the layer covering it and the
// button that most politely gets rid of it: close, then "no thanks", then
// reject / necessary only, then accept / OK.
export function dismissTargetInPage() {
  const element = this.nodeType === 1 ? this : this.parentElement;
  if (!element) return { none: 'nothing' };
  const box = element.getBoundingClientRect();
  const pointX = Math.min(Math.max(box.left + box.width / 2, 0), window.innerWidth - 1);
  const pointY = Math.min(Math.max(box.top + box.height / 2, 0), window.innerHeight - 1);
  const coveringElement = document.elementFromPoint(pointX, pointY);
  if (!coveringElement) return { none: 'nothing' };

  // Walk up to the outermost fixed/sticky or dialog ancestor: that is the layer.
  let layer = coveringElement;
  for (let current = coveringElement; current && current !== document.body; current = current.parentElement) {
    const currentStyle = getComputedStyle(current);
    const isDialog = current.tagName === 'DIALOG' || /dialog/.test(current.getAttribute('role') || '');
    if (isDialog || currentStyle.position === 'fixed' || currentStyle.position === 'sticky') layer = current;
  }

  const buttonCategories = [
    /^(close|dismiss|×|✕|✖|x)$|\bclose\b|\bdismiss\b/i,
    /no,? thanks|not now|maybe later|\bskip\b|continue without/i,
    /reject|decline|refuse|necessary only|only necessary|essential only|only essential/i,
    /accept|agree|got it|^ok$|^okay$|allow all|i understand/i,
  ];
  const candidateControls = Array.from(layer.querySelectorAll('button,[role=button],a,input[type=button],input[type=submit]'));
  function labelOf(control) {
    return (control.getAttribute('aria-label') || control.innerText || control.value || control.title || '').replace(/\s+/g, ' ').trim();
  }
  for (const categoryPattern of buttonCategories) {
    for (const control of candidateControls) {
      const controlLabel = labelOf(control);
      if (!categoryPattern.test(controlLabel)) continue;
      const controlBox = control.getBoundingClientRect();
      if (controlBox.width * controlBox.height < 4) continue;
      return { x: Math.round(controlBox.left + controlBox.width / 2), y: Math.round(controlBox.top + controlBox.height / 2), label: controlLabel.slice(0, 40) };
    }
  }
  const layerRole = layer.getAttribute('role') || layer.tagName.toLowerCase();
  const layerName = (layer.getAttribute('aria-label') || layer.innerText || '').replace(/\s+/g, ' ').trim().slice(0, 60);
  return { none: `${layerRole} "${layerName}"` };
}

// Main world, `this` = the element behind a ref. Fills it, or explains why not.
// Password, one-time-code and card fields are always refused.
export function fillFieldInPage(text) {
  const element = this;
  if (!element || !element.isConnected) return { error: 'unavailable' };
  const tagName = String(element.tagName || '').toUpperCase();
  const typeAttribute = String((element.getAttribute && element.getAttribute('type')) || '').toLowerCase();
  const autocompleteAttribute = String((element.getAttribute && element.getAttribute('autocomplete')) || '').toLowerCase();
  const sensitiveAutocompleteTokens = ['one-time-code', 'cc-number', 'cc-csc', 'current-password', 'new-password'];
  const isPasswordInput = tagName === 'INPUT' && (typeAttribute === 'password' || String(element.type).toLowerCase() === 'password');
  const hasSensitiveAutocomplete = sensitiveAutocompleteTokens.some((token) => autocompleteAttribute.includes(token));
  if (isPasswordInput || hasSensitiveAutocomplete) return { error: 'sensitive' };
  if (element.disabled === true || element.readOnly === true) return { error: 'unavailable' };

  function fireInputAndChange(target) {
    target.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
    target.dispatchEvent(new Event('change', { bubbles: true }));
  }

  if (tagName === 'SELECT') {
    const options = Array.from(element.options);
    const wantedText = String(text).trim().toLowerCase();
    const exactMatch = options.find((option) => option.text.trim().toLowerCase() === wantedText || String(option.value).toLowerCase() === wantedText);
    const prefixMatch = exactMatch || options.find((option) => option.text.trim().toLowerCase().startsWith(wantedText));
    if (!prefixMatch) return { error: 'noOption', options: options.slice(0, 25).map((option) => option.text.trim()) };
    element.value = prefixMatch.value;
    prefixMatch.selected = true;
    fireInputAndChange(element);
    return { ok: true };
  }

  if (tagName === 'INPUT' || tagName === 'TEXTAREA') {
    const fillableInputTypes = ['', 'text', 'search', 'email', 'url', 'tel', 'number'];
    if (tagName === 'INPUT' && !fillableInputTypes.includes(typeAttribute)) return { error: 'unsupportedType' };
    const valuePrototype = tagName === 'INPUT' ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype;
    const nativeValueSetter = Object.getOwnPropertyDescriptor(valuePrototype, 'value').set;
    element.focus();
    // The prototype setter bypasses framework wrappers (React and friends
    // track the instance setter), so their change detection sees the input event.
    nativeValueSetter.call(element, text);
    fireInputAndChange(element);
    const retained = element.value === text || (typeAttribute === 'number' && Number(element.value) === Number(text));
    return retained ? { ok: true } : { error: 'notRetained' };
  }

  if (element.isContentEditable) {
    let editingHost = element;
    while (editingHost.parentElement && editingHost.parentElement.isContentEditable) editingHost = editingHost.parentElement;
    editingHost.focus();
    const selection = window.getSelection();
    const range = document.createRange();
    range.selectNodeContents(editingHost);
    selection.removeAllRanges();
    selection.addRange(range);
    return { contentEditable: true };
  }
  return { error: 'notEditable' };
}

// Main world, `this` = a contenteditable element. Returns its editing host's text.
export function editorTextInPage() {
  let editingHost = this;
  while (editingHost.parentElement && editingHost.parentElement.isContentEditable) editingHost = editingHost.parentElement;
  return (editingHost.innerText || editingHost.textContent || '').replace(/\s+/g, ' ').trim();
}

// Main world, `this` = a contenteditable element. Last-resort text insertion.
export function editorExecCommandInPage(text) {
  let editingHost = this;
  while (editingHost.parentElement && editingHost.parentElement.isContentEditable) editingHost = editingHost.parentElement;
  editingHost.focus();
  document.execCommand('selectAll');
  if (text === '') return document.execCommand('delete');
  return document.execCommand('insertText', false, text);
}

// Main world. What has keyboard focus, looking through shadow roots.
export function focusedEditableInPage() {
  let focusedElement = document.activeElement;
  while (focusedElement && focusedElement.shadowRoot && focusedElement.shadowRoot.activeElement) {
    focusedElement = focusedElement.shadowRoot.activeElement;
  }
  if (!focusedElement || focusedElement === document.body || focusedElement === document.documentElement) return { kind: 'none' };
  const tagName = String(focusedElement.tagName || '').toUpperCase();
  const typeAttribute = String((focusedElement.getAttribute && focusedElement.getAttribute('type')) || '').toLowerCase();
  if (tagName === 'INPUT' && typeAttribute === 'password') return { kind: 'password' };
  const textInputTypes = ['', 'text', 'search', 'email', 'url', 'tel', 'number'];
  const isTextInput = tagName === 'INPUT' && textInputTypes.includes(typeAttribute) && !focusedElement.readOnly && !focusedElement.disabled;
  const isTextArea = tagName === 'TEXTAREA' && !focusedElement.readOnly && !focusedElement.disabled;
  if (isTextInput || isTextArea || focusedElement.isContentEditable) {
    const box = focusedElement.getBoundingClientRect();
    return { kind: 'editable', x: Math.round(box.left + box.width / 2), y: Math.round(box.top + box.height / 2) };
  }
  return { kind: 'none' };
}

// Main world. Reports up to three layers (modal dialogs, or fixed layers that
// cover a quarter of the viewport) sitting on top of the page.
export function overlayProbeInPage() {
  const viewportWidth = window.innerWidth;
  const viewportHeight = window.innerHeight;
  if (!viewportWidth || !viewportHeight) return [];
  const probePoints = [
    [0.5, 0.5], [0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75],
  ];
  const blockingDescriptions = [];
  const seenLayers = new Set();
  for (const [fractionX, fractionY] of probePoints) {
    const hitElement = document.elementFromPoint(viewportWidth * fractionX, viewportHeight * fractionY);
    if (!hitElement) continue;
    let blockingLayer = hitElement.closest('dialog[open],[aria-modal=true],[role=alertdialog]');
    if (!blockingLayer) {
      for (let current = hitElement; current && current !== document.body && current !== document.documentElement; current = current.parentElement) {
        if (getComputedStyle(current).position !== 'fixed') continue;
        const box = current.getBoundingClientRect();
        const coveredWidth = Math.max(0, Math.min(box.right, viewportWidth) - Math.max(box.left, 0));
        const coveredHeight = Math.max(0, Math.min(box.bottom, viewportHeight) - Math.max(box.top, 0));
        if (coveredWidth * coveredHeight >= 0.25 * viewportWidth * viewportHeight) {
          blockingLayer = current;
          break;
        }
      }
    }
    if (!blockingLayer || seenLayers.has(blockingLayer)) continue;
    if (blockingLayer.tagName && blockingLayer.tagName.toLowerCase() === 'deskbuddy-presence') continue;
    seenLayers.add(blockingLayer);
    const layerRole = blockingLayer.getAttribute('role') || (blockingLayer.tagName === 'DIALOG' ? 'dialog' : 'layer');
    const layerName = (blockingLayer.getAttribute('aria-label') || blockingLayer.innerText || '').replace(/\s+/g, ' ').trim().slice(0, 80);
    blockingDescriptions.push(`${layerRole} "${layerName}"`);
    if (blockingDescriptions.length >= 3) break;
  }
  return blockingDescriptions;
}

// Main world. Case-insensitive text search in the visible page text.
export function textPresentInPage(lowercaseNeedle) {
  const bodyText = document.body ? document.body.innerText || '' : '';
  return bodyText.toLowerCase().includes(lowercaseNeedle);
}

// Main world, `this` = an element. The URL a download of it would fetch.
export function linkURLInPage() {
  const element = this.nodeType === 1 ? this : this.parentElement;
  if (!element) return null;
  const link = element.closest('a[href]');
  if (link) return link.href;
  if (element.currentSrc) return element.currentSrc;
  if (element.src) return element.src;
  return null;
}

// Main world, `this` = the element behind an upload ref.
export function fileTargetInPage() {
  const element = this.nodeType === 1 ? this : this.parentElement;
  if (!element) return { kind: 'gone' };
  if (element.tagName === 'INPUT' && String(element.type).toLowerCase() === 'file') {
    return { kind: 'input', multiple: element.multiple === true };
  }
  if (element.tagName === 'LABEL' && element.control && String(element.control.type).toLowerCase() === 'file') {
    return { kind: 'inner', multiple: element.control.multiple === true };
  }
  const innerFileInputs = element.querySelectorAll ? element.querySelectorAll('input[type=file]') : [];
  if (innerFileInputs.length === 1) return { kind: 'inner', multiple: innerFileInputs[0].multiple === true };
  return { kind: 'chooser' };
}

// Main world, `this` = a label or container. Returns the file input it holds.
export function fileInputOfInPage() {
  const element = this.nodeType === 1 ? this : this.parentElement;
  if (element.tagName === 'LABEL' && element.control) return element.control;
  return element.querySelector('input[type=file]');
}

// Isolated world. Collects one base64 chunk of one staged file.
export function stageChunkInPage(fileIndex, chunkIndex, base64Data) {
  const store = (window.__deskbuddyUploadParts = window.__deskbuddyUploadParts || {});
  const fileParts = (store[fileIndex] = store[fileIndex] || []);
  if (chunkIndex !== fileParts.length) return false;
  const binaryText = atob(base64Data);
  const bytes = new Uint8Array(binaryText.length);
  for (let byteIndex = 0; byteIndex < binaryText.length; byteIndex += 1) bytes[byteIndex] = binaryText.charCodeAt(byteIndex);
  fileParts.push(bytes);
  return true;
}

// Isolated world, `this` = a file input. Hands the collected files to the page
// the way a drop would, then returns the sizes the input actually holds.
export function giveFilesInPage(fileDescriptions) {
  const store = window.__deskbuddyUploadParts || {};
  window.__deskbuddyUploadParts = {};
  const dataTransfer = new DataTransfer();
  for (const fileDescription of fileDescriptions) {
    const fileParts = store[fileDescription.fileIndex] || [];
    const file = new File(fileParts, fileDescription.name, { type: fileDescription.mimeType, lastModified: fileDescription.lastModified });
    dataTransfer.items.add(file);
  }
  this.files = dataTransfer.files;
  this.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
  this.dispatchEvent(new Event('change', { bubbles: true }));
  return Array.from(this.files || []).map((file) => file.size);
}

// Main world. The CSS viewport, so screenshot pixels can match click_at.
export function viewportSizeInPage() {
  return { width: window.innerWidth, height: window.innerHeight };
}

// Isolated world. Reads the main content as markdown-like text plus tables as CSV.
export function extractContentInPage(limits) {
  const skippedTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'SVG', 'CANVAS', 'IFRAME', 'INPUT', 'TEXTAREA', 'SELECT', 'BUTTON', 'OPTION', 'DESKBUDDY-PRESENCE']);
  const chromeTags = new Set(['NAV', 'HEADER', 'FOOTER', 'ASIDE']);
  const bodyTextLength = (document.body && document.body.innerText || '').length;

  let contentRoot = document.querySelector('main,[role=main]');
  let skipChrome = false;
  if (!contentRoot || (contentRoot.innerText || '').length < 0.25 * bodyTextLength) {
    contentRoot = document.body;
    skipChrome = true;
  }
  if (!contentRoot) return null;

  function isHidden(element) {
    if (element.hidden || element.getAttribute('aria-hidden') === 'true') return true;
    const elementStyle = getComputedStyle(element);
    return elementStyle.display === 'none' || elementStyle.visibility === 'hidden';
  }
  function csvCell(cellText) {
    const cleanText = cellText.replace(/\s+/g, ' ').trim();
    return /[",\n]/.test(cleanText) ? `"${cleanText.replace(/"/g, '""')}"` : cleanText;
  }

  const tables = [];
  let tableCharacterCount = 0;
  function readTable(tableElement) {
    if (tables.length >= limits.maximumTables) return;
    const rowElements = Array.from(tableElement.querySelectorAll('tr,[role=row]'));
    const rows = [];
    let truncated = false;
    for (const rowElement of rowElements) {
      if (rows.length >= limits.maximumRowsPerTable) { truncated = true; break; }
      const cells = Array.from(rowElement.querySelectorAll('th,td,[role=cell],[role=gridcell],[role=columnheader],[role=rowheader]'));
      if (cells.length === 0) continue;
      rows.push(cells.map((cell) => csvCell(cell.innerText || cell.textContent || '')).join(','));
    }
    if (rows.length === 0) return;
    let csv = rows.join('\n');
    const remaining = limits.maximumTableChars - tableCharacterCount;
    if (remaining <= 0) return;
    if (csv.length > remaining) { csv = csv.slice(0, remaining); truncated = true; }
    tableCharacterCount += csv.length;
    const captionElement = tableElement.querySelector('caption');
    const tableEntry = { rows: rows.length, csv };
    if (captionElement) tableEntry.caption = captionElement.innerText.replace(/\s+/g, ' ').trim();
    if (truncated) tableEntry.truncated = true;
    tables.push(tableEntry);
  }

  const outputLines = [];
  let currentLine = '';
  function flushLine() {
    const trimmedLine = currentLine.replace(/[ \t]+/g, ' ').trim();
    if (trimmedLine) outputLines.push(trimmedLine);
    currentLine = '';
  }
  function walk(node, listContext) {
    if (node.nodeType === 3) {
      currentLine += node.textContent;
      return;
    }
    if (node.nodeType !== 1) return;
    const element = node;
    const tagName = element.tagName;
    if (skippedTags.has(tagName)) return;
    if (skipChrome && chromeTags.has(tagName)) return;
    if (isHidden(element)) return;
    if (tagName === 'TABLE' || element.getAttribute('role') === 'table' || element.getAttribute('role') === 'grid') {
      flushLine();
      readTable(element);
      outputLines.push(`[table ${tables.length}]`);
      return;
    }
    const headingMatch = /^H([1-6])$/.exec(tagName);
    if (headingMatch) {
      flushLine();
      currentLine = '#'.repeat(Number(headingMatch[1])) + ' ' + (element.innerText || '');
      flushLine();
      return;
    }
    if (tagName === 'IMG') {
      const altText = (element.getAttribute('alt') || '').trim();
      if (altText) currentLine += ` [image: ${altText}] `;
      return;
    }
    if (tagName === 'A') {
      const linkText = (element.innerText || '').replace(/\s+/g, ' ').trim();
      const linkHref = element.href || '';
      if (linkText && /^https?:/.test(linkHref)) {
        currentLine += ` [${linkText}](${linkHref}) `;
        return;
      }
    }
    if (tagName === 'BR') { flushLine(); return; }
    if (tagName === 'LI') {
      flushLine();
      const ordinal = listContext && listContext.ordered ? `${++listContext.counter}. ` : '- ';
      currentLine = ordinal;
      for (const childNode of element.childNodes) walk(childNode, null);
      flushLine();
      return;
    }
    const isList = tagName === 'UL' || tagName === 'OL';
    const childListContext = isList ? { ordered: tagName === 'OL', counter: 0 } : listContext;
    const isBlock = /^(P|DIV|SECTION|ARTICLE|UL|OL|DL|DT|DD|BLOCKQUOTE|PRE|FIGURE|FIGCAPTION|MAIN|FORM|FIELDSET|HR)$/.test(tagName);
    if (isBlock) flushLine();
    for (const childNode of element.childNodes) walk(childNode, childListContext);
    if (isBlock) flushLine();
  }
  walk(contentRoot, null);
  flushLine();

  let text = outputLines.join('\n');
  let truncated = false;
  if (text.length > limits.maximumTextChars) {
    text = text.slice(0, limits.maximumTextChars);
    truncated = true;
  }
  return { url: location.href, title: document.title, text, tables, truncated };
}

// Isolated world. Draws (or hides, or removes) the presence overlay: a glow on
// the window edge, a small cursor that glides to the point of action, and a
// speech bubble with the job's progress line. Everything lives in a closed
// shadow root owned by this isolated world, so the page cannot read or drive it.
export function presenceInPage(options) {
  const elementTagName = 'deskbuddy-presence';
  let presence = window.__deskbuddyPresence;
  if (presence && !presence.hostElement.isConnected) presence = null;

  if (options.action === 'remove') {
    if (presence) presence.hostElement.remove();
    document.querySelectorAll(elementTagName).forEach((leftover) => leftover.remove());
    window.__deskbuddyPresence = null;
    return true;
  }
  if (options.action === 'hide' || options.action === 'unhide') {
    if (presence) presence.hostElement.style.display = options.action === 'hide' ? 'none' : 'block';
    return true;
  }

  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches || document.hidden;
  if (!presence) {
    const hostElement = document.createElement(elementTagName);
    hostElement.setAttribute('aria-hidden', 'true');
    hostElement.style.cssText = 'all:initial;position:fixed;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none;display:block;';
    const shadowRoot = hostElement.attachShadow({ mode: 'closed' });
    shadowRoot.innerHTML = `
      <style>
        :host { all: initial; }
        .glow { position: fixed; inset: 0; pointer-events: none; border-radius: 10px; }
        .glow .ring { position: absolute; inset: 0; padding: 3px; border-radius: 10px;
          background: conic-gradient(from var(--angle, 0deg), var(--tint), transparent 30%, var(--tint) 55%, transparent 80%, var(--tint));
          -webkit-mask: linear-gradient(#000 0 0) content-box, linear-gradient(#000 0 0);
          -webkit-mask-composite: xor; mask-composite: exclude; opacity: 0.85; }
        .glow .band { position: absolute; inset: 0; box-shadow: inset 0 0 28px 6px var(--tint-soft); border-radius: 10px; }
        .cursor { position: fixed; left: 0; top: 0; width: 16px; height: 16px; transform-origin: 0 0;
          transition: transform var(--glide, 240ms) cubic-bezier(0.2, 0.8, 0.2, 1); }
        .cursor svg { display: block; transform: rotate(-35deg); transform-origin: 0 0; filter: drop-shadow(0 1px 2px rgba(0,0,0,0.35)); }
        .ripple { position: fixed; width: 28px; height: 28px; margin: -14px 0 0 -14px; border-radius: 50%;
          border: 2px solid var(--tint); opacity: 0; pointer-events: none; }
        .ripple.on { animation: deskbuddy-ripple 420ms ease-out; }
        .bubble { position: fixed; left: 0; top: 0; max-width: 260px; padding: 6px 10px; border-radius: 12px;
          background: #2b2d31; color: #f2f3f5; font: 500 12px/1.35 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
          box-shadow: 0 2px 10px rgba(0,0,0,0.25); transition: transform var(--glide, 240ms) cubic-bezier(0.2, 0.8, 0.2, 1); }
        .bubble .dots span { display: inline-block; width: 4px; height: 4px; margin-left: 3px; border-radius: 50%; background: #c9ccd1; animation: deskbuddy-pulse 1s infinite; }
        .bubble .dots span:nth-child(2) { animation-delay: 0.15s; } .bubble .dots span:nth-child(3) { animation-delay: 0.3s; }
        .hidden { display: none; }
        @keyframes deskbuddy-ripple { from { opacity: 0.9; transform: scale(0.4); } to { opacity: 0; transform: scale(1.6); } }
        @keyframes deskbuddy-pulse { 0%, 100% { opacity: 0.3; } 50% { opacity: 1; } }
      </style>
      <div class="glow"><div class="band"></div><div class="ring"></div></div>
      <div class="ripple"></div>
      <div class="cursor"><svg width="16" height="16" viewBox="0 0 16 16"><path d="M1 1 L15 8 L8 9.5 L5.5 15 Z" fill="#8a8f98" stroke="#ffffff" stroke-width="1.2" stroke-linejoin="round"/></svg></div>
      <div class="bubble"><span class="words"></span><span class="dots"><span></span><span></span><span></span></span></div>`;
    (document.body || document.documentElement).appendChild(hostElement);
    presence = {
      hostElement,
      glow: shadowRoot.querySelector('.glow'),
      cursor: shadowRoot.querySelector('.cursor'),
      ripple: shadowRoot.querySelector('.ripple'),
      bubble: shadowRoot.querySelector('.bubble'),
      words: shadowRoot.querySelector('.words'),
      shownLine: '',
      cursorX: window.innerWidth * 0.5,
      cursorY: window.innerHeight * 0.4,
      angle: 0,
      spinTimer: null,
      wordTimer: null,
    };
    window.__deskbuddyPresence = presence;
  }

  presence.hostElement.style.display = 'block';
  presence.glow.style.setProperty('--tint', options.color);
  presence.glow.style.setProperty('--tint-soft', options.color + '55');
  presence.cursor.style.setProperty('--glide', `${reduceMotion ? 0 : options.glideMs}ms`);
  presence.bubble.style.setProperty('--glide', `${reduceMotion ? 0 : options.glideMs}ms`);
  presence.ripple.style.setProperty('--tint', options.color);

  if (!reduceMotion && !presence.spinTimer) {
    presence.spinTimer = setInterval(() => {
      presence.angle = (presence.angle + 3) % 360;
      presence.glow.style.setProperty('--angle', `${presence.angle}deg`);
    }, 40);
  }
  if (reduceMotion && presence.spinTimer) {
    clearInterval(presence.spinTimer);
    presence.spinTimer = null;
  }

  presence.cursor.classList.toggle('hidden', !options.cursor);
  presence.bubble.classList.toggle('hidden', !options.cursor);
  if (!options.cursor) return true;

  if (options.point) {
    presence.cursorX = Math.max(0, Math.min(window.innerWidth - 4, options.point.x));
    presence.cursorY = Math.max(0, Math.min(window.innerHeight - 4, options.point.y));
  }
  presence.cursor.style.transform = `translate(${presence.cursorX}px, ${presence.cursorY}px)`;
  const bubbleX = Math.min(presence.cursorX + 18, window.innerWidth - 280);
  const bubbleY = Math.min(presence.cursorY + 18, window.innerHeight - 40);
  presence.bubble.style.transform = `translate(${Math.max(4, bubbleX)}px, ${Math.max(4, bubbleY)}px)`;

  if (options.click) {
    presence.ripple.style.left = `${presence.cursorX}px`;
    presence.ripple.style.top = `${presence.cursorY}px`;
    presence.ripple.classList.remove('on');
    void presence.ripple.offsetWidth;
    presence.ripple.classList.add('on');
  }

  // A new line appears word by word, pausing a little longer after
  // punctuation. A line already on screen is shown whole at once.
  const line = options.say || '';
  if (line !== presence.shownLine) {
    presence.shownLine = line;
    clearTimeout(presence.wordTimer);
    const lineWords = line.split(' ');
    if (reduceMotion) {
      presence.words.textContent = line;
    } else {
      presence.words.textContent = '';
      let wordIndex = 0;
      const showNextWord = () => {
        if (wordIndex >= lineWords.length) return;
        const word = lineWords[wordIndex];
        presence.words.textContent += (wordIndex === 0 ? '' : ' ') + word;
        wordIndex += 1;
        presence.wordTimer = setTimeout(showNextWord, /[.,;:!?]$/.test(word) ? 220 : 90);
      };
      showNextWord();
    }
  }
  return true;
}

// Main world fallback used at the end of a turn when the isolated world is gone.
export const REMOVE_PRESENCE_EXPRESSION = "document.querySelectorAll('deskbuddy-presence').forEach((element) => element.remove())";

// Builds `(<function source>)(<json args>)` for Runtime.evaluate.
export function expressionCalling(pageFunction, ...functionArguments) {
  const argumentText = functionArguments.map((argument) => JSON.stringify(argument)).join(', ');
  return `(${pageFunction.toString()})(${argumentText})`;
}

import { useEffect, useRef } from 'react';

const DELAY = 450;
const GAP = 8;

// Returning to a field after a request is not a new request for help.
let restoring: HTMLElement | null = null;
export function restoreFocus(element: HTMLElement) {
  restoring = element;
  try { element.focus(); } finally { restoring = null; }
}

// One overlay outside the scrolling panel, also for disabled buttons and SVG points.
// Use the embedded DOM's basic geometry APIs, without relying on native title popups.
function owner(target: EventTarget | null): Element | null {
  let node = target as Element | null;
  while (node && node.getAttribute) {
    if (node.getAttribute('data-hint')) return node;
    node = node.parentElement;
  }
  return null;
}

function position(tip: HTMLElement, anchor: Element) {
  const bounds = (document.querySelector('.panel') || document.body).getBoundingClientRect();
  const rect = anchor.getBoundingClientRect();
  tip.style.width = Math.min(374, bounds.width - 2 * GAP) + 'px';
  const { width, height } = tip.getBoundingClientRect();
  const left = rect.left;
  const above = rect.top - GAP - height;
  const below = rect.bottom + GAP;
  tip.style.left = Math.max(bounds.left + GAP, Math.min(left, bounds.right - GAP - width)) + 'px';
  tip.style.top = Math.max(bounds.top + GAP, above >= bounds.top + GAP ? above : Math.min(below, bounds.bottom - GAP - height)) + 'px';
}

export function ControlHints() {
  const overlay = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const tip = overlay.current!;
    let active: Element | null = null;
    let timer: number | undefined;
    let mouseDown = false;
    let priorDescription: string | null = null;

    function hide() {
      window.clearTimeout(timer);
      if (!active) return;
      if (tip.textContent) {
        if (priorDescription) active.setAttribute('aria-describedby', priorDescription);
        else active.removeAttribute('aria-describedby');
      }
      active = null;
      tip.style.display = 'none';
      tip.textContent = '';
    }
    function show(anchor: Element) {
      const text = anchor.getAttribute('data-hint');
      if (!text || !document.body.contains(anchor)) return hide();
      tip.textContent = text;
      tip.style.display = 'block';
      position(tip, anchor);
      priorDescription = anchor.getAttribute('aria-describedby');
      anchor.setAttribute('aria-describedby', priorDescription ? priorDescription + ' ' + tip.id : tip.id);
    }
    function enter(event: MouseEvent) {
      const anchor = owner(event.target);
      if (mouseDown || anchor === active) return;
      hide();
      active = anchor;
      if (anchor) timer = window.setTimeout(() => show(anchor), DELAY);
    }
    function leave(event: MouseEvent) {
      if (active && owner(event.relatedTarget) !== active) hide();
    }
    function focus(event: FocusEvent) {
      if (mouseDown || event.target === restoring) return;
      hide();
      active = owner(event.target);
      if (active) show(active);
    }
    function press() { mouseDown = true; hide(); }
    function release() { mouseDown = false; }
    function reset() { release(); hide(); }
    function key(event: KeyboardEvent) {
      if (event.key === 'Escape' && active && tip.textContent) {
        // The first Escape dismisses the hint, leaving the picker or panel open.
        event.preventDefault();
        event.stopPropagation();
      }
      reset();
    }
    document.addEventListener('mouseover', enter, true);
    document.addEventListener('mouseout', leave, true);
    document.addEventListener('focus', focus, true);
    document.addEventListener('blur', hide, true);
    document.addEventListener('mousedown', press, true);
    document.addEventListener('mouseup', release, true);
    document.addEventListener('keydown', key, true);
    document.addEventListener('scroll', hide, true);
    window.addEventListener('resize', reset);
    window.addEventListener('blur', reset);
    return () => {
      hide();
      document.removeEventListener('mouseover', enter, true);
      document.removeEventListener('mouseout', leave, true);
      document.removeEventListener('focus', focus, true);
      document.removeEventListener('blur', hide, true);
      document.removeEventListener('mousedown', press, true);
      document.removeEventListener('mouseup', release, true);
      document.removeEventListener('keydown', key, true);
      document.removeEventListener('scroll', hide, true);
      window.removeEventListener('resize', reset);
      window.removeEventListener('blur', reset);
    };
  }, []);
  return <div id="control-hint" className="control-hint" role="tooltip" ref={overlay} />;
}

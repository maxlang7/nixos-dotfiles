// A direct link opens one post; block movement to another post in the same page.
const initialPost = location.pathname.match(/^\/(?:p|reel|tv)\/[a-z0-9_-]+/i)?.[0];
if (initialPost) {
  setInterval(() => {
    const currentPost = location.pathname.match(/^\/(?:p|reel|tv)\/[a-z0-9_-]+/i)?.[0];
    if (currentPost && currentPost !== initialPost) location.replace(chrome.runtime.getURL('blocked.html'));
  }, 200);
}
// Links inside Instagram should not lead into browsing.
document.addEventListener('click', event => {
  if (!initialPost) return;
  const link = event.composedPath().find(node => node instanceof HTMLAnchorElement && node.href);
  if (!link) return;
  const target = new URL(link.href, location.href);
  if ((target.hostname === 'instagram.com' || target.hostname.endsWith('.instagram.com')) &&
      target.pathname.replace(/\/$/, '') !== location.pathname.replace(/\/$/, '')) {
    event.preventDefault();
    event.stopImmediatePropagation();
  }
}, true);
// Instagram reels can advance to another reel through wheel or arrow keys.
document.addEventListener('wheel', event => {
  if (location.pathname.startsWith('/reel/')) event.preventDefault();
}, {capture: true, passive: false});
document.addEventListener('keydown', event => {
  if (location.pathname.startsWith('/reel/') && ['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown'].includes(event.key)) {
    event.preventDefault();
    event.stopImmediatePropagation();
  }
}, true);

document.addEventListener('touchmove', event => {
  if (location.pathname.startsWith('/reel/')) event.preventDefault();
}, {capture: true, passive: false});

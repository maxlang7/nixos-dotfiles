// Single-page navigation can change the URL without a network request.
function allowed(url) {
  try {
    const {hostname, pathname} = new URL(url);
    if (hostname === 'reddit.com' || hostname.endsWith('.reddit.com')) {
      return /^\/r\/[^/]+\/comments\/[a-z0-9]+(?:\/|$)/i.test(pathname);
    }
    if (hostname === 'instagram.com' || hostname.endsWith('.instagram.com')) {
      return /^\/(?:p|reels?|tv)\/[a-z0-9_-]+(?:\/|$)/i.test(pathname) ||
        /^\/(?:accounts\/login|challenge)(?:\/|$)/.test(pathname);
    }
  } catch { /* Invalid URLs are blocked. */ }
  return false;
}
chrome.webNavigation.onHistoryStateUpdated.addListener(({tabId, frameId, url}) => {
  if (frameId === 0 && !allowed(url)) {
    chrome.tabs.update(tabId, {url: chrome.runtime.getURL('blocked.html')});
  }
}, {url: [{hostSuffix: 'reddit.com'}, {hostSuffix: 'instagram.com'}]});

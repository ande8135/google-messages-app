/*
 * The one piece of Relay that has to run in the web page's own JavaScript world.
 * (Everything else lives in an isolated world the page cannot see: bridge.js.)
 *
 * Google creates an <input type=file> when the attach button is pressed and
 * then calls input.click(), which would open a file dialog. While the bridge
 * has asked for it (via a DOM event), this intercepts that call, marks the input
 * and skips the dialog so the bridge can feed it files instead.
 * It exposes no globals and carries no data or message channel.
 */
(() => {
  'use strict';
  const proto = HTMLInputElement.prototype;
  const originalClick = proto.click;
  const originalPicker = proto.showPicker;
  let active = false;

  const wrap = (original) =>
    function () {
      if (active && this.type === 'file') {
        this.setAttribute('data-relay-captured', '1');
        // Google's input is usually never added to the page; add it (hidden) so the bridge can find it.
        if (!this.isConnected) {
          this.setAttribute('data-relay-orphan', '1');
          this.style.display = 'none';
          document.documentElement.appendChild(this);
        }
        return undefined;
      }
      return original ? original.apply(this, arguments) : undefined;
    };
  proto.click = wrap(originalClick);
  if (originalPicker) proto.showPicker = wrap(originalPicker);

  document.addEventListener('relay-capture-start', () => {
    active = true;
  });
  document.addEventListener('relay-capture-stop', () => {
    active = false;
  });
})();

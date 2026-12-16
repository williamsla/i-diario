// offline.js substitui window.XMLHttpRequest por um wrapper sem prototype.open/send.
// O footer do Bullet (development) executa XMLHttpRequest.prototype.open.name e
// dispara: TypeError: Cannot read properties of undefined (reading 'name').
(function () {
  var nativeXHR = window.XMLHttpRequest;

  if (!nativeXHR || !nativeXHR.prototype || typeof nativeXHR.prototype.open !== 'function') {
    return;
  }

  var nativePrototype = nativeXHR.prototype;
  var current = nativeXHR;

  try {
    Object.defineProperty(window, 'XMLHttpRequest', {
      configurable: true,
      enumerable: true,
      get: function () {
        return current;
      },
      set: function (value) {
        if (value && (!value.prototype || typeof value.prototype.open !== 'function')) {
          try {
            value.prototype = nativePrototype;
          } catch (e) {}
        }

        current = value;
      }
    });
  } catch (e) {}
})();

'use strict';

const base = '/v1/browser/passkeys/';
const flowId = location.hash.slice(1);
const title = document.getElementById('title');
const status = document.getElementById('status');
const actions = document.getElementById('actions');
const passkey = document.getElementById('passkey');
const securityKey = document.getElementById('security-key');
let request;

function decode(value) {
  return Uint8Array.from(atob(value.replace(/-/g, '+').replace(/_/g, '/')), character => character.charCodeAt(0));
}

function encode(value) {
  return btoa(Array.from(new Uint8Array(value), byte => String.fromCharCode(byte)).join(''))
    .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function parsePublicKey(publicKey) {
  const key = { ...publicKey, challenge: decode(publicKey.challenge) };
  if (key.user) key.user = { ...key.user, id: decode(key.user.id) };
  for (const name of ['allowCredentials', 'excludeCredentials']) {
    if (key[name]) key[name] = key[name].map(item => ({ ...item, id: decode(item.id) }));
  }
  return key;
}

function encodeCredential(credential) {
  if (typeof credential.toJSON === 'function') return credential.toJSON();
  const response = { clientDataJSON: encode(credential.response.clientDataJSON) };
  if ('attestationObject' in credential.response) {
    response.attestationObject = encode(credential.response.attestationObject);
    if (typeof credential.response.getTransports === 'function') {
      response.transports = credential.response.getTransports();
    }
  } else {
    response.authenticatorData = encode(credential.response.authenticatorData);
    response.signature = encode(credential.response.signature);
    response.userHandle = credential.response.userHandle ? encode(credential.response.userHandle) : null;
  }
  return {
    id: credential.id,
    rawId: encode(credential.rawId),
    type: credential.type,
    response,
    clientExtensionResults: credential.getClientExtensionResults(),
  };
}

async function post(route, body) {
  const response = await fetch(base + route, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
    mode: 'cors',
    credentials: 'omit',
    redirect: 'error',
    cache: 'no-store',
    referrerPolicy: 'no-referrer',
  });
  if (!response.ok) throw new Error('The Meridian request could not be completed.');
  return response.status === 204 ? undefined : response.json();
}

async function verify(useSecurityKey) {
  passkey.disabled = true;
  securityKey.disabled = true;
  status.textContent = useSecurityKey ? 'Follow your browser’s security key prompt.' : 'Follow your browser’s passkey prompt.';
  let credential;
  try {
    const publicKey = parsePublicKey(request.publicKey);
    if (useSecurityKey) {
      publicKey.hints = ['security-key'];
      if (request.kind === 'register') {
        publicKey.authenticatorSelection = { ...publicKey.authenticatorSelection, authenticatorAttachment: 'cross-platform' };
      }
    }
    credential = request.kind === 'register'
      ? await navigator.credentials.create({ publicKey })
      : await navigator.credentials.get({ publicKey });
  } catch {
    status.textContent = 'Verification was canceled or unavailable. You can try again or return to Meridian.';
    passkey.disabled = false;
    securityKey.disabled = false;
    return;
  }
  if (!credential) {
    status.textContent = 'Choose a passkey or return to Meridian.';
    passkey.disabled = false;
    securityKey.disabled = false;
    return;
  }
  actions.hidden = true;
  try {
    await post('finish', { flowId, credential: encodeCredential(credential) });
    title.textContent = 'Verification complete';
    status.textContent = 'You can close this page and return to Meridian.';
  } catch {
    status.textContent = 'Open Meridian to check the result or start a new request.';
  }
}

async function prepare() {
  if (!/^[A-Za-z0-9_-]{43}$/.test(flowId) || !window.PublicKeyCredential) {
    status.textContent = 'Open this request from Meridian in a browser that supports passkeys.';
    return;
  }
  history.replaceState(null, '', location.pathname);
  try {
    request = await post('options', { flowId });
    if (!request.publicKey || !['signIn', 'register'].includes(request.kind)) throw new Error('Invalid request');
    title.textContent = request.kind === 'register' ? 'Add a Meridian passkey' : 'Sign in to Meridian';
    status.textContent = 'Continue if you opened this page from Meridian. A hardware security key may ask for its PIN.';
    passkey.textContent = request.kind === 'register' ? 'Create a passkey' : 'Use a passkey';
    actions.hidden = false;
  } catch {
    status.textContent = 'This request is unavailable. Open Meridian to start a new one.';
  }
}

passkey.addEventListener('click', () => verify(false));
securityKey.addEventListener('click', () => verify(true));
void prepare();

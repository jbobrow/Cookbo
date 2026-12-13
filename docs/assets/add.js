// cookbo.app/add: a link an AI assistant writes with a recipe inside it.
// The recipe travels in the fragment, the part after "#", which browsers
// never send to a server, and this page sends nothing anywhere. It shows
// the recipe, and Open in Cookbo hands it to the app's import preview.
//
//   https://cookbo.app/add#text=<percent-encoded recipe text>
//   https://cookbo.app/add#b64=<base64url of the UTF-8 text>  (for scripts)

// The most text the app reads as one recipe (RecipeTextImporter.maxLength)
export const MAX_LENGTH = 100_000;

/** The recipe text a fragment carries, or null if it holds none or can't be read. */
export function decodeFragment(hash) {
  const fragment = String(hash ?? '').replace(/^#/, '');
  const match = /^(text|b64)=([\s\S]*)$/.exec(fragment);
  if (!match) return null;
  const [, kind, value] = match;

  let text;
  try {
    // decodeURIComponent keeps "+" as a plus sign, as the app does
    text = kind === 'text' ? decodeURIComponent(value) : decodeBase64URL(value);
  } catch {
    return null;
  }
  if (!text.trim() || text.length > MAX_LENGTH) return null;
  return text;
}

function decodeBase64URL(value) {
  const base64 = value.replace(/-/g, '+').replace(/_/g, '/');
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(base64)) throw new Error('not base64url');
  const padded = base64.padEnd(Math.ceil(base64.length / 4) * 4, '=');
  const bytes = Uint8Array.from(atob(padded), (c) => c.charCodeAt(0));
  return new TextDecoder('utf-8', { fatal: true }).decode(bytes);
}

/** The link that opens the recipe in Cookbo's import preview. */
export function importLink(text) {
  return `cookbook://import?text=${encodeURIComponent(text)}`;
}

// ─── The page ───

function show() {
  const text = decodeFragment(location.hash);
  document.getElementById('recipe-view').hidden = text === null;
  document.getElementById('empty-view').hidden = text !== null;
  if (text === null) return;

  // The fragment is untrusted: shown as text, never as markup
  document.getElementById('recipe-text').textContent = text;
  document.getElementById('open').href = importLink(text);

  const copy = document.getElementById('copy');
  copy.textContent = 'Copy Recipe';
  copy.onclick = async () => {
    try {
      await navigator.clipboard.writeText(text);
      copy.textContent = 'Copied';
    } catch {
      copy.textContent = 'Couldn’t Copy';
    }
  };
}

if (typeof document !== 'undefined') {
  show();
  addEventListener('hashchange', show);
}

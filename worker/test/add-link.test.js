// cookbo.app/add reads a recipe from the link's fragment and hands it to
// the app as cookbook://import?text=. These mirror the link half of
// CookbookTests/ImportLinkTests.swift.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { decodeFragment, importLink, MAX_LENGTH } from '../../docs/assets/add.js';

const RECIPE = '# Crème Brûlée\n\nServes 4 + extra\n\n## Ingredients\n- 2 cups cream\n- ½ cup sugar 🍮\n\n## Directions\n1. Bake.';

const base64url = (text) => Buffer.from(text, 'utf8').toString('base64url');

test('#text= and #b64= decode to the same string', () => {
  assert.equal(decodeFragment('#text=' + encodeURIComponent(RECIPE)), RECIPE);
  assert.equal(decodeFragment('#b64=' + base64url(RECIPE)), RECIPE);
  // Padded, standard base64 reads too
  assert.equal(decodeFragment('#b64=' + Buffer.from(RECIPE, 'utf8').toString('base64')), RECIPE);
});

test('a plus sign stays a plus sign', () => {
  assert.equal(decodeFragment('#text=Salt+pepper%20%2B%20oil'), 'Salt+pepper + oil');
});

test('the fragment works with or without its #', () => {
  assert.equal(decodeFragment('text=Toast'), 'Toast');
});

test('malformed input returns nothing', () => {
  for (const hash of [
    '', '#', null, undefined,
    '#text=', '#text=%20%0A', '#b64=',
    '#text=%E0%A4%A',            // a cut-off percent escape
    '#b64=not*base64!',
    '#b64=' + Buffer.from([0xff, 0xfe, 0xfd]).toString('base64url'),  // not UTF-8
    '#recipe=Toast',
    '#url=https%3A%2F%2Fexample.com',
  ]) {
    assert.equal(decodeFragment(hash), null, String(hash));
  }
});

test('text longer than one recipe returns nothing', () => {
  assert.equal(decodeFragment('#text=' + 'a'.repeat(MAX_LENGTH)), 'a'.repeat(MAX_LENGTH));
  assert.equal(decodeFragment('#text=' + 'a'.repeat(MAX_LENGTH + 1)), null);
});

test('the app link carries the text intact', () => {
  const link = importLink(RECIPE);
  assert.ok(link.startsWith('cookbook://import?text='));
  const url = new URL(link);
  // The app reads the query as percent-encoded, with "+" as itself
  assert.equal(decodeURIComponent(url.search.slice('?text='.length)), RECIPE);
  assert.ok(!link.includes('+'), 'every + is escaped');
});

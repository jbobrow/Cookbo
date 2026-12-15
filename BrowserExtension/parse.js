// Recipe extraction for the cookbo.app live-import demo.
//
// Mirrors the JSON-LD path of the app's parser (Shared/RecipeParserCore.swift):
// find schema.org Recipe objects in <script type="application/ld+json">, walking
// @graph and ItemList nesting, and prefer the candidate with the most steps.
// The app also has Instagram and HTML-heuristic fallbacks; the demo doesn't.

const LD_JSON = /<script[^>]*type\s*=\s*["']?application\/ld\+json["']?[^>]*>([\s\S]*?)<\/script>/gi;

/** @returns {object|null} a recipe, or null if the page has none */
export function parseRecipe(html, sourceURL) {
  let best = null;

  for (const match of html.matchAll(LD_JSON)) {
    let json;
    try {
      json = JSON.parse(match[1].trim());
    } catch {
      continue;
    }

    for (const candidate of collectRecipeCandidates(json)) {
      const recipe = extractRecipe(candidate, sourceURL);
      if (!recipe) continue;
      // A list of steps beats a one-paragraph summary
      if (!best || recipe.steps.length > best.steps.length) best = recipe;
    }
  }

  if (!best || (best.ingredients.length === 0 && best.steps.length === 0)) return null;
  return best;
}

function isRecipeType(type) {
  if (typeof type === 'string') return type === 'Recipe';
  if (Array.isArray(type)) return type.includes('Recipe');
  return false;
}

export function collectRecipeCandidates(value) {
  const results = [];
  if (Array.isArray(value)) {
    for (const item of value) results.push(...collectRecipeCandidates(item));
  } else if (value && typeof value === 'object') {
    if (isRecipeType(value['@type'])) results.push(value);
    if (Array.isArray(value['@graph'])) {
      for (const item of value['@graph']) results.push(...collectRecipeCandidates(item));
    }
    if (Array.isArray(value.itemListElement)) {
      for (const element of value.itemListElement) {
        if (element && typeof element === 'object') {
          results.push(...collectRecipeCandidates(element.item ?? element));
        }
      }
    }
  }
  return results;
}

function extractRecipe(dict, sourceURL) {
  if (!isRecipeType(dict['@type'])) return null;

  const ingredients = asArray(dict.recipeIngredient)
    .filter((i) => typeof i === 'string')
    // Some sites put the whole list in one string, a line each
    .flatMap((i) => i.replace(/<br\s*\/?>|<\/(?:p|li|div)>/gi, '\n').split('\n'))
    .map((i) => tidyDecimals(stripLeadingBullets(stripHTML(i))))
    .filter(Boolean);

  const { steps, otherMethods } = extractSteps(dict.recipeInstructions);
  const description = withoutSteps(stripHTML(typeof dict.description === 'string' ? dict.description : ''), steps);

  return {
    title: withoutSiteName(stripHTML(typeof dict.name === 'string' ? dict.name : '')),
    image: extractImage(dict.image, sourceURL),
    ingredients,
    steps,
    prepMinutes: minutes(dict.prepTime),
    cookMinutes: minutes(dict.cookTime),
    totalMinutes: minutes(dict.totalTime),
    yield: extractYield(dict.recipeYield),
    // The app saves this as the recipe's Notes, along with any other way
    // to make it ("The Crockpot")
    notes: [description, ...otherMethods].filter(Boolean).join('\n\n'),
    source: hostname(sourceURL),
    sourceURL,
  };
}

const DECIMAL_AMOUNT = /(?<![\d.,/\p{L}])\d*\.\d+(?![\d/]|[.,]\d)/gu;
// A metric unit or % straight after a number, or after the range it starts
const METRIC_UNIT = /^(?:\s*(?:-|–|to)\s*[\d.]+)?[\s-]*(?:(?:kg|gr?|gm|mg|ml|cl|dl|l|cm|mm|(?:kilo|milli|centi|deci)?(?:gram|liter|litre|meter|metre)s?|kilos?)\b|[%°])/i;
const FRACTIONS = [
  [0, ''], [1 / 8, '⅛'], [1 / 6, '⅙'], [1 / 4, '¼'], [1 / 3, '⅓'], [3 / 8, '⅜'], [1 / 2, '½'],
  [5 / 8, '⅝'], [2 / 3, '⅔'], [3 / 4, '¾'], [5 / 6, '⅚'], [7 / 8, '⅞'], [1, ''],
];

/**
 * "0.33333334326744 cup butter" → "⅓ cup butter". The amount a line starts
 * with, and any long decimal after it, becomes a fraction; metric amounts and
 * percentages stay decimal; a long decimal that isn't a common fraction is cut
 * to three significant digits. Same as RecipeParserCore.tidyingDecimals.
 */
export function tidyDecimals(line) {
  return line.replace(DECIMAL_AMOUNT, (number, offset) => {
    const value = Number(number);
    const decimals = number.length - number.indexOf('.') - 1;
    const isMetric = METRIC_UNIT.test(line.slice(offset + number.length));
    const leads = /^(?:[\d\s.½¼¾⅓⅔⅛⅜⅝⅞⅙⅚–-]|to\b)*$/.test(line.slice(0, offset));
    const fraction = !isMetric && (leads || decimals >= 3) ? fractionLabel(value) : null;
    if (fraction) return fraction;
    // Three decimals before a metric unit may be a thousand: "1.500 g"
    if (decimals > 3 || (decimals === 3 && !isMetric)) return threeDigits(value);
    return number;
  });
}

function fractionLabel(value) {
  const whole = Math.floor(value);
  // As close as two decimals bring it: 0.33, 0.67, 0.13
  const match = FRACTIONS.find(([amount]) => Math.abs(value - whole - amount) < 0.0068);
  if (!match) return null;
  const count = whole + (match[0] === 1 ? 1 : 0);
  return count === 0 ? match[1] || null : `${count}${match[1]}`;
}

function threeDigits(value) {
  if (!(value > 0)) return '0';
  return String(Number(value.toFixed(Math.max(0, 2 - Math.floor(Math.log10(value))))));
}

function extractSteps(instructions) {
  if (!instructions) return { steps: [], otherMethods: [] };

  if (typeof instructions === 'string') {
    // In HTML the paragraphs are the steps, and a newline inside one only wraps it
    const text = /<\/?(?:p|li|div|br)\b/i.test(instructions) ? instructions.replace(/\s+/g, ' ') : instructions;
    const withBreaks = text
      .replace(/<\/(?:p|li|div)>/gi, '\n')
      .replace(/<br\s*\/?>/gi, '\n');
    const steps = stripHTML(withBreaks, { keepNewlines: true })
      .split('\n')
      .map((s) => s.trim())
      .filter(Boolean);
    return { steps, otherMethods: [] };
  }

  const steps = [];
  // The same dish made another way ("The Crockpot"), kept for the notes
  const otherMethods = [];
  for (const step of asArray(instructions)) {
    if (typeof step === 'string') {
      steps.push(step);
    } else if (step && typeof step === 'object') {
      if (typeof step.text === 'string' && step.text && step['@type'] !== 'HowToSection') {
        steps.push(step.text);
      } else if (Array.isArray(step.itemListElement)) {
        // HowToSection (or a bare list): flatten its HowToSteps
        const sectionSteps = [];
        for (const item of step.itemListElement) {
          if (typeof item === 'string') sectionSteps.push(item);
          else if (item?.text) sectionSteps.push(item.text);
          else if (item?.name) sectionSteps.push(item.name);
        }
        // Another way to make it doesn't come after the first
        const sectionName = stripHTML(typeof step.name === 'string' ? step.name : '');
        if (steps.length > 0 && isOtherMethod(sectionName)) {
          const numbered = splitNumberedSteps(sectionSteps.map((s) => stripHTML(s)).filter(Boolean))
            .map((s, i) => `${i + 1}. ${s}`);
          otherMethods.push([sectionName, ...numbered].join('\n'));
        } else {
          steps.push(...sectionSteps);
        }
      } else if (typeof step.name === 'string' && step.name) {
        steps.push(step.name);
      }
    }
  }
  return { steps: splitNumberedSteps(steps.map((s) => stripHTML(s)).filter(Boolean)), otherMethods };
}

/** "Chicken in a Pot with Orzo | Recipes" is the page's title, not the recipe's. */
export function withoutSiteName(title) {
  return title.split(' | ')[0].trim() || title;
}

/** Some sites repeat the whole method in the description; the notes keep only what comes before it. */
export function withoutSteps(description, steps) {
  if (steps.length < 2) return description;
  const start = description.indexOf(steps[0]);
  if (start === -1 || !description.includes(steps.at(-1))) return description;
  return description.slice(0, start).trim();
}

/** A section that makes the same dish another way: "The Crockpot", "Instant Pot", "Stovetop Method". */
export function isOtherMethod(sectionName) {
  return /\b(crock-?\s?pot|slow[- ]?cooker|instant\s?pot|pressure[- ]?cooker|multi-?cooker|air[- ]?fryer)\b|\b(stove-?\s?top|oven|grill)\s+(method|version|directions|instructions)\b/i.test(sectionName);
}

/**
 * Some sites publish a whole method as one step, numbered inline: "1. Preheat
 * the oven to 325° F.2. Arrange the onions…". Each number becomes its own
 * step, but only when they count up 1, 2, 3… from the very start, so a stray
 * "2." in the middle of a step never splits it.
 */
export function splitNumberedSteps(steps) {
  return steps.flatMap((step) => {
    const text = step.trim();
    const picked = [];
    for (const match of text.matchAll(/(?:^|(?<=[\s.!?)]))(\d{1,2})\.\s+(?=\p{L})/gu)) {
      if (picked.length === 0 && match.index !== 0) break;
      if (Number(match[1]) === picked.length + 1) picked.push({ start: match.index, end: match.index + match[0].length });
    }
    if (picked.length < 2) return [step];
    return picked
      .map((p, i) => text.slice(p.end, i + 1 < picked.length ? picked[i + 1].start : text.length).trim())
      .filter(Boolean);
  });
}

function extractImage(image, sourceURL) {
  let url = null;
  if (typeof image === 'string') url = image;
  else if (Array.isArray(image)) {
    const first = image[0];
    url = typeof first === 'string' ? first : first?.url ?? null;
  } else if (image && typeof image === 'object') url = image.url ?? null;

  if (typeof url !== 'string' || !url) return null;
  try {
    const resolved = new URL(url, sourceURL);
    return resolved.protocol === 'https:' || resolved.protocol === 'http:' ? resolved.href : null;
  } catch {
    return null;
  }
}

function extractYield(value) {
  const first = Array.isArray(value) ? value.find((v) => typeof v === 'string') ?? value[0] : value;
  if (typeof first === 'number') return `${first} servings`;
  return typeof first === 'string' ? stripHTML(first) : null;
}

/** ISO 8601 duration (PT1H30M) to whole minutes; also tolerates a day part (P1DT2H). */
export function minutes(duration) {
  if (typeof duration !== 'string') return 0;
  const m = duration.match(/^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?$/i);
  if (!m) return 0;
  const [, d = 0, h = 0, min = 0, s = 0] = m;
  return Math.round(Number(d) * 1440 + Number(h) * 60 + Number(min) + Number(s) / 60);
}

const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', frac12: '½', frac14: '¼', frac34: '¾', deg: '°', ndash: '–', mdash: '—', rsquo: '’', lsquo: '‘', rdquo: '”', ldquo: '“', hellip: '…' };

export function decodeEntities(text) {
  return text.replace(/&(#x[0-9a-f]+|#\d+|[a-z][a-z0-9]*);/gi, (whole, code) => {
    if (code[0] === '#') {
      const n = code[1] === 'x' || code[1] === 'X' ? parseInt(code.slice(2), 16) : parseInt(code.slice(1), 10);
      return Number.isFinite(n) && n > 0 && n < 0x110000 ? String.fromCodePoint(n) : whole;
    }
    return ENTITIES[code.toLowerCase()] ?? whole;
  });
}

export function stripHTML(text, { keepNewlines = false } = {}) {
  const noTags = String(text).replace(/<[^>]*>/g, ' ');
  // Some sites double-encode (&amp;frac12;), so decode twice
  const decoded = decodeEntities(decodeEntities(noTags));
  const collapsed = keepNewlines
    ? decoded.replace(/[^\S\n]+/g, ' ')
    : decoded.replace(/\s+/g, ' ');
  return collapsed.trim();
}

function stripLeadingBullets(text) {
  return text.replace(/^[\s•▪■◦·*\-–]+/, '').trim();
}

function asArray(value) {
  if (value == null) return [];
  return Array.isArray(value) ? value : [value];
}

function hostname(url) {
  try {
    return new URL(url).hostname.replace(/^www\./, '');
  } catch {
    return '';
  }
}

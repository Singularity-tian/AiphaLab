// Estimate uncached text usage for a set of equity research runs, in USD.
// Example: node docs/examples/research-cost.mjs 10 16000 2400 2.50 15 15
// Use total tokens per run across all prompts, including the synthesis step.
// Pricing varies by model and provider. See https://openai.com/api/pricing/
const args = process.argv.slice(2).map(Number);
const [runs, input, output, inputRate, outputRate, reserve = 0] = args;
if (args.length < 5 || args.length > 6 ||
    !args.every(n => Number.isFinite(n) && n >= 0) ||
    ![runs, input, output].every(Number.isSafeInteger)) {
  console.error('Usage: node research-cost.mjs runs inputTokensPerRun outputTokensPerRun inputUSDPerMillion outputUSDPerMillion [reservePercent]');
  process.exit(1);
}
const perRun = (input * inputRate + output * outputRate) / 1_000_000;
const base = runs * perRun;
const extra = base * reserve / 100;
console.log(JSON.stringify({
  runs,
  inputTokens: input * runs,
  outputTokens: output * runs,
  budgetedTokens: Math.ceil((input + output) * runs * (1 + reserve / 100)),
  usdPerRun: perRun,
  baseUSD: base.toFixed(2),
  reserveUSD: extra.toFixed(2),
  totalUSD: (base + extra).toFixed(2),
}, null, 2));

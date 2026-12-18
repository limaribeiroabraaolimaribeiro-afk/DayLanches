const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const source = fs.readFileSync(path.join(root, 'script.js'), 'utf8');
const html = fs.readFileSync(path.join(root, 'gestao.html'), 'utf8');
const expected = [8, 8, 10, 12, 14, 17, 19, 20, 25, 28, 28, 30, 32, 32, 32, 35];
const context = vm.createContext({});
vm.runInContext(source.match(/function getDeliveryFeeByDistanceTable\(distanceKm\) \{[\s\S]*?\n\}/)[0], context);
const calculate = context.getDeliveryFeeByDistanceTable;

test('taxa correta por km e distância fracionária', () => {
  expected.forEach((fee, i) => {
    assert.equal(calculate(i + 1), fee, `${i + 1} km`);
    assert.equal(calculate(i + 0.1), fee, `${i + 0.1} km`);
  });
});

test('acima de 16 km não extrapola a tarifa', () => {
  assert.equal(calculate(16.01), null);
  assert.equal(calculate(17), null);
  assert.match(source, /Para entregas acima de 16 km/);
});

test('tabela da Gestão é igual à do checkout', () => {
  const section = html.slice(html.indexOf('<!-- Card: Taxas de entrega'), html.indexOf('<!-- Card: WhatsApp da loja'));
  const actual = [];
  for (const [, from, to, price] of section.matchAll(/<tr><td>(\d+)(?:–(\d+))? km<\/td><td>R\$ (\d+),00<\/td><\/tr>/g)) {
    for (let km = Number(from); km <= Number(to || from); km++) actual[km - 1] = Number(price);
  }
  assert.deepEqual(actual, expected);
  assert.match(section, /Acima de 16 km/);
});

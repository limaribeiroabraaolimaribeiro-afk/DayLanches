const { test, expect } = require('@playwright/test');

const message = 'Estaremos fechados nos dias 24 e 25 de dezembro devido ao Natal. Retornamos dia 26/12, às 18h. Feliz Natal!';
const burger = { id: 'burger-1', name: 'X-Bacon', description: 'Hambúrguer', price: 34.9, category: 'hamburguer', active: true };
const acai = { id: 'acai-1', name: 'Açaí 300ml', description: 'Açaí', price: 25, category: 'acai', active: true };

async function openCatalog(page, products) {
  await page.clock.setFixedTime(new Date('2026-12-24T15:57:00Z'));
  await page.addInitScript(({ products, message }) => {
    window.testProducts = products;
    window.supabaseClient = {
      from(table) {
        return {
          select() { return this; },
          eq() { return this; },
          in() { return this; },
          order() {
            return Promise.resolve({ data: window.testProducts.filter(p => p.active), error: null });
          },
          then(resolve) { resolve({ data: [], error: null }); },
          single() {
            if (table !== 'store_settings') throw new Error('Tabela inesperada: ' + table);
            return Promise.resolve({ data: { special_hours: [
              { start: '2026-12-24', end: '2026-12-25', label: 'Natal', open: false, message },
              { start: '2026-12-26', end: '2026-12-30', label: 'Fim de ano', open: true, from: '18:00', to: '22:00' }
            ] }, error: null });
          }
        };
      }
    };
  }, { products, message });
  // Sem conexão real com Supabase, pagamentos, imagens ou serviços externos.
  await page.route('**/*', route => {
    const url = new URL(route.request().url());
    if (url.hostname !== '127.0.0.1' && url.hostname !== 'localhost') return route.abort();
    if (['/supabase-config.js', '/products-data.js', '/split-payments.js'].includes(url.pathname)) {
      return route.fulfill({ contentType: 'application/javascript', body: '' });
    }
    return route.continue();
  });
  await page.goto('/index.html');
  await expect(page.locator('#store-status-banner')).toContainText(message);
}

test('oculta categorias sem produtos ativos também na busca, sem ocultar categorias por texto pesquisado', async ({ page }) => {
  await openCatalog(page, [burger, { ...acai, active: false }]);
  await expect(page.locator('.cat-chip[data-category="acai"]')).toBeHidden();
  await expect(page.locator('.cat-chip[data-category="hamburguer"]')).toBeVisible();
  await expect(page.locator('#products-grid .product-card')).toHaveCount(1);
  await page.locator('#search-input').click();
  await expect(page.locator('.sp-chip[data-category="acai"]')).toBeHidden();
  await expect(page.locator('.sp-chip[data-category="hamburguer"]')).toBeVisible();
  await page.evaluate(() => { closeSearchPage(); handleSearch('não existe'); });
  await expect(page.locator('#empty-state')).toBeVisible();
  await expect(page.locator('.cat-chip[data-category="hamburguer"]')).toBeVisible();
});

test('categoria volta ao ser reativada e seleção vazia retorna a Todos', async ({ page }) => {
  await openCatalog(page, [burger, acai]);
  await page.locator('.cat-chip[data-category="acai"]').click();
  await expect(page.locator('#products-grid')).toContainText('Açaí 300ml');
  await page.evaluate(async () => {
    window.testProducts = window.testProducts.filter(p => p.category !== 'acai');
    await loadProductsFromDatabase();
    renderProducts();
  });
  await expect(page.locator('.cat-chip[data-category="acai"]')).toBeHidden();
  await expect(page.locator('.cat-chip[data-category="all"]')).toHaveAttribute('aria-pressed', 'true');
  await expect(page.locator('#products-grid')).toContainText('X-Bacon');
  await page.evaluate(async p => {
    window.testProducts.push(p);
    await loadProductsFromDatabase();
    renderProducts();
  }, acai);
  await expect(page.locator('.cat-chip[data-category="acai"]')).toBeVisible();
});

test('catálogo vazio confirmado não ressuscita produtos de demonstração', async ({ page }) => {
  await openCatalog(page, []);
  await expect(page.locator('#products-grid .product-card')).toHaveCount(0);
  await expect(page.locator('#empty-state')).toBeVisible();
  await expect(page.locator('.cat-chip:not([hidden])')).toHaveCount(1);
  await page.locator('#search-input').click();
  await expect(page.locator('#sp-categories-section')).toBeHidden();
  await expect(page.locator('.sp-suggest-card')).toHaveCount(0);
});

for (const width of [320, 360, 390, 430, 768, 1280]) {
  test('banner de Natal mantém todo o texto dentro do cartão a ' + width + 'px', async ({ page }) => {
    await page.setViewportSize({ width, height: 900 });
    await openCatalog(page, [burger]);
    await expect(page.locator('html')).toHaveClass(/day-christmas/);
    await expect(page.locator('#store-status-banner')).toHaveClass(/closed/);
    for (const zoom of ['100%', '125%']) {
      await page.evaluate(zoom => { document.documentElement.style.fontSize = zoom; }, zoom);
      const { banner, text, title, span } = await page.evaluate(() => {
        const box = selector => {
          const r = document.querySelector(selector).getBoundingClientRect();
          return { top: r.top, bottom: r.bottom, left: r.left, right: r.right };
        };
        return { banner: box('#store-status-banner'), text: box('.store-banner-text'),
          title: box('.store-banner-text strong'), span: box('.store-banner-text span') };
      });
      for (const rect of [text, title, span]) {
        expect(rect.top).toBeGreaterThanOrEqual(banner.top);
        expect(rect.bottom).toBeLessThanOrEqual(banner.bottom);
        expect(rect.left).toBeGreaterThanOrEqual(banner.left);
        expect(rect.right).toBeLessThanOrEqual(banner.right);
      }
    }
  });
}

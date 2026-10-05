// Rode no console do Safari (Develop > Show JavaScript Console) em qualquer
// página de humblebundle.com estando logado. Baixa humble-export.json.
(async () => {
  const keys = await (await fetch('/api/v1/user/order?all_tpkds=true&ajax=true')).json();
  const orders = [];
  for (const { gamekey } of keys) {
    orders.push(await (await fetch(`/api/v1/order/${gamekey}?all_tpkds=true`)).json());
    console.log(`${orders.length}/${keys.length} ${gamekey}`);
  }
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([JSON.stringify(orders)], { type: 'application/json' }));
  a.download = 'humble-export.json';
  a.click();
  console.log(`done — ${orders.length} orders`);
})();

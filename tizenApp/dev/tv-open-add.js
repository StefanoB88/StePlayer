// Opens Impostazioni → Aggiungi lista on the TV (dev).
new Promise(function (resolve) {
  // `texts`: the label in Italian and in English (the app follows the TV language).
  function byText(sel, texts) {
    var all = document.querySelectorAll(sel);
    for (var i = 0; i < all.length; i++) for (var k = 0; k < texts.length; k++) if (all[i].textContent.indexOf(texts[k]) >= 0) return all[i];
    return null;
  }
  setTimeout(function () {
    byText('.rail-item', ['Impostazioni', 'Settings']).click();
    setTimeout(function () {
      byText('[data-focus]', ['Aggiungi lista', 'Add playlist']).click();
      setTimeout(function () { resolve(document.body.innerText.slice(0, 400).replace(/\n/g, ' | ')); }, 6000);
    }, 1500);
  }, 2500);
})

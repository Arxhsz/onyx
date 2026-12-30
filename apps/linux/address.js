const $ = id => document.getElementById(id), told = new URLSearchParams(location.search);
$('address').value = told.get('address') || '';
$('why').textContent = told.get('why') || '';
$('form').onsubmit = async event => {
  event.preventDefault();
  if (!$('address').value.trim()) return $('address').focus();
  $('go').disabled = true; $('go').textContent = 'Connecting…'; $('why').textContent = '';
  $('why').textContent = await window.onyx.use($('address').value);
  $('go').disabled = false; $('go').textContent = 'Connect';
};

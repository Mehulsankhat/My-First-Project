const loader = document.getElementById('school-loader');
let depth = 0;
let timer;
export async function withSchoolLoader(message, task) {
  depth++;
  clearTimeout(timer);
  loader.hidden = false;
  document.getElementById('school-loader-message').textContent = message;
  document.getElementById('app').inert = true;
  timer = setTimeout(() => { loader.hidden = true; document.getElementById('app').inert = false; }, 20000);
  try { return await task(); }
  finally { if (--depth === 0) { clearTimeout(timer); loader.hidden = true; document.getElementById('app').inert = false; } }
}

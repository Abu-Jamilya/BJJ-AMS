'use strict';
document.querySelectorAll('[data-filter]').forEach(input => {
  const table = document.getElementById(input.dataset.filter);
  const empty = table.closest('.panel').querySelector('.no-match');
  input.addEventListener('input', () => {
    const query = input.value.trim().toLocaleLowerCase('en');
    let matches = 0;
    for (const row of table.tBodies[0].rows) {
      row.hidden = !row.textContent.toLocaleLowerCase('en').includes(query);
      if (!row.hidden) matches++;
    }
    empty.hidden = matches > 0;
  });
});

const eventPicker = document.querySelector('[data-event-picker]');
if (eventPicker) {
  const details = eventPicker.form.querySelector('[data-new-event]');
  const showEventFields = () => {
    const creating = eventPicker.value === 'new';
    details.hidden = !creating;
    details.disabled = !creating;
    details.querySelectorAll('[data-required-for-new]').forEach(input => {
      input.required = creating;
    });
  };
  eventPicker.addEventListener('change', showEventFields);
  window.addEventListener('pageshow', showEventFields);
  showEventFields();
}

// "Print / PDF" buttons open the browser's print dialog (choose "Save as PDF" there).
document.querySelectorAll('[data-print]').forEach(button => {
  button.addEventListener('click', () => window.print());
});

// Attendance on the session form: find by name, mark or clear everyone shown, live count.
const athleteGrid = document.querySelector('[data-athlete-grid]');
if (athleteGrid) {
  const fieldset = athleteGrid.closest('fieldset');
  const filter = fieldset.querySelector('[data-athlete-filter]');
  const count = fieldset.querySelector('[data-marked-count]');
  const boxes = [...athleteGrid.querySelectorAll('input[type=checkbox]')];
  const showCount = () => {
    const n = boxes.filter(b => b.checked).length;
    count.textContent = n ? `${n} marked` : '';
  };
  filter.addEventListener('input', () => {
    const query = filter.value.trim().toLocaleLowerCase();
    boxes.forEach(b => { b.closest('label').hidden = !b.closest('label').textContent.toLocaleLowerCase().includes(query); });
  });
  // Enter in the search box ticks the only match instead of submitting the form.
  filter.addEventListener('keydown', event => {
    if (event.key !== 'Enter') return;
    event.preventDefault();
    const shown = boxes.filter(b => !b.closest('label').hidden);
    if (shown.length === 1) { shown[0].checked = true; filter.value = ''; filter.dispatchEvent(new Event('input')); showCount(); }
  });
  fieldset.querySelectorAll('[data-mark]').forEach(button => {
    button.addEventListener('click', () => {
      boxes.filter(b => !b.closest('label').hidden).forEach(b => { b.checked = button.dataset.mark === 'all'; });
      showCount();
    });
  });
  athleteGrid.addEventListener('change', showCount);
  window.addEventListener('pageshow', showCount);
  showCount();
}

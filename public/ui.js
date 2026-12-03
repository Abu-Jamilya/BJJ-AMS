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

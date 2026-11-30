'use strict';

const consolePanel = document.querySelector('[data-console]');
if (consolePanel) {
  const controls = consolePanel.querySelector('.console-controls');
  const select = consolePanel.querySelector('select');
  const button = consolePanel.querySelector('.run');
  const status = consolePanel.querySelector('[role="status"]');
  const stages = [...consolePanel.querySelectorAll('[data-stage]')];
  const captions = stages.map(stage => stage.querySelector('[data-caption]'));
  const defaults = captions.map(caption => caption.textContent);
  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
  const samples = {
    deliver: {
      steps: [['done', 'An allowed sender. Verification code 482913 detected on the phone.'], ['done', 'Delivered over the paired Bluetooth connection.'], ['done', 'Saved in history. The Mac sends an acknowledgement and shows a notification if permitted.']],
      result: 'Delivered · one new entry in Mac history.'
    },
    queue: {
      steps: [['done', 'The text passes your filters.'], ['hold', 'The Mac is out of range. The text waits on the phone for reconnection.']],
      result: 'Queued on Android · nothing sent to the Mac yet.'
    },
    block: {
      steps: [['hold', 'The sender matches a block rule. The text stays in the phone’s Messages app.']],
      result: 'Stopped on Android · nothing entered the queue.'
    }
  };
  let run = 0;

  function reset() {
    run += 1;
    stages.forEach((stage, i) => {
      delete stage.dataset.state;
      captions[i].textContent = defaults[i];
    });
    button.removeAttribute('aria-disabled');
    status.textContent = 'Choose a sample and run the signal.';
  }

  select.addEventListener('change', reset);
  button.addEventListener('click', async () => {
    if (button.getAttribute('aria-disabled') === 'true') return;
    reset();
    const current = run;
    const sample = samples[select.value];
    button.setAttribute('aria-disabled', 'true');
    status.textContent = 'Tracing sample…';
    for (const [i, [state, caption]] of sample.steps.entries()) {
      if (!reduceMotion.matches) {
        stages[i].dataset.state = 'active';
        await new Promise(resolve => setTimeout(resolve, 350));
        if (current !== run) return;
      }
      stages[i].dataset.state = state;
      captions[i].textContent = caption;
    }
    for (const caption of captions.slice(sample.steps.length)) caption.textContent = 'Not reached in this sample.';
    status.textContent = sample.result;
    button.removeAttribute('aria-disabled');
  });
  controls.hidden = false;
}

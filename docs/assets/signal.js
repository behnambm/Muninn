'use strict';

const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');

/* Ripple burst — 12 sparks from the pointer, one effect per click. */
function burst(event) {
  if (reduceMotion.matches) return;
  const x = event.clientX;
  const y = event.clientY;
  for (let i = 0; i < 12; i += 1) {
    const spark = document.createElement('span');
    const angle = (i / 12) * Math.PI * 2 + (i % 2) * 0.2;
    const distance = 26 * (i % 2 ? 0.68 : 1);
    spark.className = 'spark';
    spark.style.left = `${x}px`;
    spark.style.top = `${y}px`;
    spark.style.setProperty('--dx', `${Math.cos(angle) * distance}px`);
    spark.style.setProperty('--dy', `${Math.sin(angle) * distance}px`);
    spark.addEventListener('animationend', () => spark.remove(), { once: true });
    document.body.appendChild(spark);
  }
}
document.querySelectorAll('.burst').forEach((el) => {
  el.addEventListener('pointerdown', burst, { passive: true });
});

/* Cascade — each group rises into place once, staggered 12ms. */
const groups = [...document.querySelectorAll('.cascade')];
if (groups.length) {
  if ('IntersectionObserver' in window && !reduceMotion.matches) {
    const observer = new IntersectionObserver((entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        entry.target.classList.add('in');
        observer.unobserve(entry.target);
      }
    }, { rootMargin: '0px 0px -8% 0px' });

    for (const group of groups) {
      if (group.getBoundingClientRect().top < window.innerHeight * 0.9) {
        group.classList.add('in');
        continue;
      }
      [...group.children].forEach((child, i) => {
        child.style.setProperty('--i', String(Math.min(i, 12)));
      });
      group.classList.add('cascade-ready');
      observer.observe(group);
    }
  } else {
    groups.forEach((group) => group.classList.add('in'));
  }
}

/* Transmission simulator. */
const consolePanel = document.querySelector('[data-console]');
if (consolePanel) {
  const controls = consolePanel.querySelector('.console-controls');
  const select = consolePanel.querySelector('select');
  const button = consolePanel.querySelector('.run');
  const status = consolePanel.querySelector('[role="status"]');
  const statusText = status.querySelector('.status-text');
  const stages = [...consolePanel.querySelectorAll('[data-stage]')];
  const captions = stages.map((stage) => stage.querySelector('[data-caption]'));
  const chips = stages.map((stage) => stage.querySelector('[data-chip]'));
  const chipTexts = chips.map((chip) => chip.querySelector('.chip-text'));
  const defaults = captions.map((caption) => caption.textContent);
  const tones = { done: 'mint', hold: 'amber', stop: 'rose' };
  const samples = {
    deliver: {
      steps: [
        ['done', 'An allowed sender. Verification code 482913 detected on the phone.', 'Passed'],
        ['done', 'Delivered over the paired Bluetooth connection.', 'Sent'],
        ['done', 'Saved in history. The Mac sends an acknowledgement and shows a notification if permitted.', 'Saved']
      ],
      result: 'Delivered · one new entry in Mac history.'
    },
    queue: {
      steps: [
        ['done', 'The text passes your filters.', 'Passed'],
        ['hold', 'The Mac is out of range. The text waits on the phone for reconnection.', 'Queued']
      ],
      result: 'Queued on Android · nothing sent to the Mac yet.'
    },
    block: {
      steps: [
        ['stop', 'The sender matches a block rule. The text stays in the phone’s Messages app.', 'Blocked']
      ],
      result: 'Stopped on Android · nothing entered the queue.'
    }
  };
  let run = 0;

  function setStatus(text) {
    statusText.textContent = text;
    if (reduceMotion.matches) return;
    statusText.classList.remove('stream');
    void statusText.offsetWidth;
    statusText.classList.add('stream');
  }

  function reset(quiet) {
    run += 1;
    stages.forEach((stage, i) => {
      delete stage.dataset.state;
      captions[i].textContent = defaults[i];
      chips[i].hidden = true;
      chips[i].removeAttribute('data-tone');
    });
    button.removeAttribute('aria-disabled');
    consolePanel.classList.remove('is-running');
    if (!quiet) setStatus('Choose a sample and run the signal.');
  }

  select.addEventListener('change', () => reset(false));

  button.addEventListener('click', async () => {
    if (button.getAttribute('aria-disabled') === 'true') return;
    reset(true);
    const current = run;
    const sample = samples[select.value];
    button.setAttribute('aria-disabled', 'true');
    consolePanel.classList.add('is-running');
    setStatus('Tracing sample…');

    for (const [i, [state, caption, label]] of sample.steps.entries()) {
      if (!reduceMotion.matches) {
        stages[i].dataset.state = 'active';
        chips[i].hidden = false;
        chips[i].dataset.tone = 'accent';
        chipTexts[i].textContent = 'Sending';
        await new Promise((resolve) => setTimeout(resolve, 350));
        if (current !== run) return;
      }
      stages[i].dataset.state = state;
      captions[i].textContent = caption;
      chips[i].hidden = false;
      chips[i].dataset.tone = tones[state];
      chipTexts[i].textContent = label;
    }

    for (const caption of captions.slice(sample.steps.length)) {
      caption.textContent = 'Not reached in this sample.';
    }
    setStatus(sample.result);
    button.removeAttribute('aria-disabled');
    consolePanel.classList.remove('is-running');
  });

  controls.hidden = false;
}

function render(state) {
  const dot = document.getElementById("dot");
  const status = document.getElementById("status");
  const endpoint = document.getElementById("endpoint");
  const last = document.getElementById("last");
  const pauseBtn = document.getElementById("pauseBtn");

  dot.className = "dot";
  if (state.paused) {
    dot.classList.add("paused");
    status.textContent = "Paused";
    pauseBtn.textContent = "Resume";
  } else if (state.connected) {
    dot.classList.add("on");
    status.textContent = "Connected";
    pauseBtn.textContent = "Pause";
  } else {
    status.textContent = "Disconnected";
    pauseBtn.textContent = "Pause";
  }

  endpoint.textContent = state.wsUrl || "ws://127.0.0.1:18765";
  last.textContent = state.lastAction || "None";
}

chrome.runtime.sendMessage({ type: "get_state" }, (state) => {
  if (state) render(state);
});

document.getElementById("pauseBtn").addEventListener("click", () => {
  chrome.runtime.sendMessage({ type: "toggle_pause" }, (state) => {
    if (state) render(state);
  });
});

document.getElementById("reconnectBtn").addEventListener("click", () => {
  chrome.runtime.sendMessage({ type: "reconnect" }, (state) => {
    if (state) render(state);
  });
});

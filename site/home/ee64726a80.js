
    (function () {
      const box = document.getElementById("floatPhone");
      const video = document.getElementById("floatPhoneVideo");
      const closeBtn = document.getElementById("floatPhoneClose");
      if (!box || !video || !closeBtn) return;

      const desktopMQ = matchMedia("(min-width: 1025px) and (hover: hover) and (pointer: fine)");
      let closed = false;
      let loaded = false;
      let userPaused = false;
      let dragged = false;

      const ensureLoaded = () => {
        if (closed || !desktopMQ.matches) return;
        if (!loaded) {
          loaded = true;
          video.src = video.dataset.src;
          video.load();
        }
        if (!userPaused && !document.hidden) {
          video.play().catch(() => {});
        }
        requestAnimationFrame(() => box.classList.add("is-ready"));
      };

      const clampIntoViewport = () => {
        if (!dragged || closed || !desktopMQ.matches) return;
        const pad = 12;
        const rect = box.getBoundingClientRect();
        const maxLeft = Math.max(pad, innerWidth - rect.width - pad);
        const maxTop = Math.max(pad, innerHeight - rect.height - pad);
        const left = Math.min(Math.max(rect.left, pad), maxLeft);
        const top = Math.min(Math.max(rect.top, pad), maxTop);
        box.style.left = left + "px";
        box.style.top = top + "px";
      };

      const syncDesktop = () => {
        if (closed) return;
        if (desktopMQ.matches) {
          ensureLoaded();
          clampIntoViewport();
        } else if (loaded) {
          video.pause();
        }
      };

      if (desktopMQ.matches) {
        setTimeout(ensureLoaded, 450);
      }
      desktopMQ.addEventListener("change", syncDesktop);
      addEventListener("resize", clampIntoViewport, { passive: true });
      document.addEventListener("visibilitychange", () => {
        if (closed || !loaded || !desktopMQ.matches) return;
        if (document.hidden) video.pause();
        else if (!userPaused) video.play().catch(() => {});
      });

      closeBtn.addEventListener("pointerdown", (e) => e.stopPropagation());
      closeBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        closed = true;
        video.pause();
        box.classList.add("is-closed");
        setTimeout(() => {
          box.remove();
        }, 320);
      });

      let startX = 0, startY = 0, origLeft = 0, origTop = 0, moved = false, activeId = null;

      box.addEventListener("pointerdown", (e) => {
        if (e.button !== 0 || e.target === closeBtn) return;
        activeId = e.pointerId;
        const rect = box.getBoundingClientRect();
        startX = e.clientX;
        startY = e.clientY;
        origLeft = rect.left;
        origTop = rect.top;
        moved = false;
        box.setPointerCapture(e.pointerId);
      });

      box.addEventListener("pointermove", (e) => {
        if (activeId !== e.pointerId) return;
        const dx = e.clientX - startX;
        const dy = e.clientY - startY;
        if (!moved && Math.hypot(dx, dy) > 4) {
          moved = true;
          dragged = true;
          box.classList.add("is-dragging");
          box.style.right = "auto";
          box.style.bottom = "auto";
        }
        if (!moved) return;
        const pad = 12;
        const rect = box.getBoundingClientRect();
        const left = Math.min(Math.max(origLeft + dx, pad), Math.max(pad, innerWidth - rect.width - pad));
        const top = Math.min(Math.max(origTop + dy, pad), Math.max(pad, innerHeight - rect.height - pad));
        box.style.left = left + "px";
        box.style.top = top + "px";
      });

      const endDrag = (e) => {
        if (activeId !== e.pointerId) return;
        activeId = null;
        if (box.hasPointerCapture(e.pointerId)) box.releasePointerCapture(e.pointerId);
        if (moved) {
          box.classList.remove("is-dragging");
        } else {
          if (video.paused) {
            userPaused = false;
            video.play().catch(() => {});
          } else {
            userPaused = true;
            video.pause();
          }
        }
      };

      box.addEventListener("pointerup", endDrag);
      box.addEventListener("pointercancel", endDrag);
    })();
  
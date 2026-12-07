;;; decklet-tts-kokoro.el --- Local Kokoro TTS for Decklet -*- lexical-binding: t; -*-

;; Author: Yilin Zhang
;; Version: 0.1.0
;; URL: https://github.com/yilin-zhang/decklet-extensions
;; Package-Requires: ((emacs "31.1") (decklet "0.1.0") (decklet-audio "0.1.0"))
;; Keywords: multimedia, tools

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;;; Commentary:

;; Generates per-card English pronunciation audio locally with Kokoro.
;; Pronunciations are kept in `decklet-tts-kokoro-manifest-file' and
;; audio in `decklet-tts-kokoro-audio-directory', one file per card id.
;; decklet-audio plays it through the resolver this package registers.

;;; Code:

(require 'subr-x)
(require 'decklet)
(require 'decklet-audio)

(defgroup decklet-tts-kokoro nil
  "Local Kokoro pronunciation generation for Decklet."
  :group 'decklet)

(defcustom decklet-tts-kokoro-project-directory
  (file-name-directory
   (or load-file-name (locate-library "decklet-tts-kokoro") default-directory))
  "Directory containing the decklet-tts-kokoro project."
  :type 'directory
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-model-directory "~/Models/Kokoro-82M/"
  "Directory containing the local Kokoro model and voices."
  :type 'directory
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-manifest-file "audio/tts-kokoro/manifest.json"
  "Pronunciation sidecar file.
A relative name is resolved against `decklet-directory'."
  :type 'file
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-audio-directory "audio/tts-kokoro"
  "Directory for Kokoro audio, keyed by card id.
A relative name is resolved against `decklet-directory'."
  :type 'directory
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-command "uv"
  "Command used to invoke the Python project."
  :type 'string
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-cli-name "decklet-tts-kokoro"
  "Python CLI entrypoint invoked through `decklet-tts-kokoro-command'."
  :type 'string
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-accent "en-us"
  "English accent used for automatic grapheme-to-phoneme conversion."
  :type '(choice (const "en-us") (const "en-gb"))
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-voice "af_heart"
  "Kokoro voice name or absolute voice .pt file."
  :type 'string
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-device "mps"
  "Torch device used for Kokoro inference."
  :type '(choice (const "mps") (const "cpu"))
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-speed 1.0
  "Kokoro speech speed multiplier."
  :type 'number
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-ffmpeg-command "ffmpeg"
  "FFmpeg executable used to encode generated MP3 files."
  :type 'string
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-trim-threshold "-55dB"
  "Silence threshold used to trim the beginning of generated audio."
  :type 'string
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-trim-keep 0.03
  "Seconds of leading silence retained after onset trimming."
  :type 'number
  :group 'decklet-tts-kokoro)

(defcustom decklet-tts-kokoro-display-log t
  "Whether long-running commands pop up the Kokoro log buffer.
Generation can take many minutes, and the log shows its progress.
Short commands never show it."
  :type 'boolean
  :group 'decklet-tts-kokoro)

(defvar decklet-tts-kokoro--buffer-name "*Decklet Kokoro TTS*"
  "Buffer used for Kokoro subprocess output.")

(defun decklet-tts-kokoro-manifest-path ()
  "Return the active Decklet Kokoro pronunciation manifest path."
  (expand-file-name decklet-tts-kokoro-manifest-file decklet-directory))

(defun decklet-tts-kokoro-audio-dir ()
  "Return the active Decklet Kokoro audio directory."
  (expand-file-name decklet-tts-kokoro-audio-directory decklet-directory))

(defun decklet-tts-kokoro-audio-path (card-id)
  "Return the Kokoro audio path for CARD-ID."
  (decklet-card-sidecar-file (decklet-tts-kokoro-audio-dir) card-id "mp3"))

(defun decklet-tts-kokoro--trash-audio (card-id)
  "Move CARD-ID's audio to the trash, if present."
  (let ((path (decklet-tts-kokoro-audio-path card-id))
        (delete-by-moving-to-trash t))
    (when (file-exists-p path)
      (delete-file path t))))

(defun decklet-tts-kokoro-audio-resolver (card-id _word)
  "Return the Kokoro audio path for CARD-ID.
WORD is accepted for the `decklet-audio' resolver contract."
  (decklet-tts-kokoro-audio-path card-id))

(defun decklet-tts-kokoro--args (subcommand)
  "Return the uv arguments that run SUBCOMMAND with the current settings."
  ;; Without `--no-sync', uv re-resolves the project, and under
  ;; `--offline' that fails once the uv cache drops the en-core-web-sm
  ;; wheel, even though it is installed.
  (list "run" "--no-sync" "--offline" decklet-tts-kokoro-cli-name subcommand
        "--db" (decklet-db-file)
        "--manifest" (decklet-tts-kokoro-manifest-path)
        "--out-dir" (decklet-tts-kokoro-audio-dir)
        "--model-dir" (expand-file-name decklet-tts-kokoro-model-directory)
        "--voice" decklet-tts-kokoro-voice
        "--accent" decklet-tts-kokoro-accent
        "--device" decklet-tts-kokoro-device
        "--speed" (number-to-string decklet-tts-kokoro-speed)
        "--ffmpeg" decklet-tts-kokoro-ffmpeg-command
        (format "--trim-threshold=%s" decklet-tts-kokoro-trim-threshold)
        "--trim-keep" (number-to-string decklet-tts-kokoro-trim-keep)))

(defun decklet-tts-kokoro--display-log (buffer)
  "Display BUFFER and keep its window scrolled to incoming output.
Does nothing when `decklet-tts-kokoro-display-log' is nil."
  (when decklet-tts-kokoro-display-log
    ;; Read when the buffer is put into a window, so it has to be set
    ;; before `display-buffer'.  It is what makes the window follow the
    ;; tail of the output as it grows.
    (with-current-buffer buffer
      (setq-local window-point-insertion-type t))
    (let ((window (display-buffer buffer)))
      (when (window-live-p window)
        ;; The buffer is reused across runs, so window point can land in
        ;; the middle of an earlier run's output.
        (with-selected-window window
          (goto-char (point-max)))))))

(defun decklet-tts-kokoro--start (name args success-message &optional show-log)
  "Start subprocess NAME with ARGS and report SUCCESS-MESSAGE.
With SHOW-LOG non-nil, display the log buffer while the command runs
so its per-card progress lines are visible, subject to
`decklet-tts-kokoro-display-log'."
  (let* ((default-directory
          (file-name-as-directory
           (expand-file-name decklet-tts-kokoro-project-directory)))
         (buffer (get-buffer-create decklet-tts-kokoro--buffer-name))
         (active (get-process name)))
    (when (and active (process-live-p active))
      (user-error "%s is already running" name))
    (with-current-buffer buffer
      (goto-char (point-max))
      (insert (format "\n[%s] %s %s\n"
                      (format-time-string "%Y-%m-%d %H:%M:%S")
                      decklet-tts-kokoro-command
                      (mapconcat #'shell-quote-argument args " "))))
    (let ((process (apply #'start-process name buffer
                          decklet-tts-kokoro-command args)))
      (set-process-query-on-exit-flag process nil)
      (when show-log
        (decklet-tts-kokoro--display-log buffer))
      (set-process-sentinel
       process
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (let ((code (process-exit-status proc)))
             (if (= 0 code)
                 (message "%s" success-message)
               (message "Decklet Kokoro command failed (code %d)" code)
               (display-buffer (process-buffer proc)))))))
      process)))

;;;###autoload
(defun decklet-tts-kokoro-install ()
  "Create or update the plugin-local Python environment with uv."
  (interactive)
  (unless (executable-find decklet-tts-kokoro-command)
    (user-error "%s executable not found" decklet-tts-kokoro-command))
  (decklet-tts-kokoro--start
   "decklet-tts-kokoro-install"
   (list "sync")
   "Decklet Kokoro environment is ready"
   t))

;;;###autoload
(defun decklet-tts-kokoro-regenerate-word (&optional prompt-for-pronunciation)
  "Regenerate Kokoro audio for the current card.
With prefix argument PROMPT-FOR-PRONUNCIATION, ask for an optional
Kokoro/Misaki phoneme override.  Empty input uses the saved
pronunciation, or automatic G2P when there is none."
  (interactive "P")
  (let* ((word (decklet-prompt-word "Word: "))
         (card-id (decklet-with-db
                    (or (decklet-get-card-id-by-word word)
                        (user-error "No Decklet card for \"%s\"" word))))
         (pronunciation
          (when prompt-for-pronunciation
            (string-trim
             (read-string
              (format "Pronunciation for %s (empty for automatic): " word)))))
         (args
          (append
           (decklet-tts-kokoro--args "generate")
           (list "--card-id" (number-to-string card-id))
           (when (and pronunciation (not (string-empty-p pronunciation)))
             (list "--pronunciation" pronunciation)))))
    (decklet-tts-kokoro--start
     "decklet-tts-kokoro-generate"
     args
     (format "Generated Kokoro audio for %s" word))))

;;;###autoload
(defun decklet-tts-kokoro-sync (&optional dry-run)
  "Sync Kokoro audio with the active Decklet DB.
Reconcile deleted and renamed cards, then generate missing audio,
using saved pronunciations and automatic G2P for cards without one.
With prefix argument DRY-RUN, report the planned work without
modifying files."
  (interactive "P")
  (decklet-tts-kokoro--start
   "decklet-tts-kokoro-sync"
   (append (decklet-tts-kokoro--args "sync")
           (when dry-run (list "--dry-run")))
   (if dry-run
       "Decklet Kokoro sync preview finished"
     "Decklet Kokoro sync finished")
   t))

(defun decklet-tts-kokoro--trash-cards (events)
  "Move cached Kokoro audio for cards in EVENTS to the trash.
Runs on delete and rename; the Python CLI reconciles the manifest on
the next sync."
  (dolist (event events)
    (decklet-tts-kokoro--trash-audio (plist-get event :card-id))))

(add-hook 'decklet-audio-resolver-functions
          #'decklet-tts-kokoro-audio-resolver)
(add-hook 'decklet-cards-deleted-functions
          #'decklet-tts-kokoro--trash-cards)
(add-hook 'decklet-cards-renamed-functions
          #'decklet-tts-kokoro--trash-cards)

(provide 'decklet-tts-kokoro)

;;; decklet-tts-kokoro.el ends here

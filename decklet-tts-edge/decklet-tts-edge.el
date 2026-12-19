;;; decklet-tts-edge.el --- Edge TTS audio generation for Decklet -*- lexical-binding: t; -*-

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

;; Generates per-card pronunciation audio with Microsoft Edge TTS.  A
;; Python CLI (`uv run decklet-tts-edge') makes the requests and writes
;; the files.  This package runs the CLI, keeps the audio in sync
;; through Decklet's card lifecycle hooks, and registers a resolver on
;; `decklet-audio-resolver-functions' for playback.
;;
;; Audio is named by card id.  Deleting or renaming a card moves its
;; audio to the trash.  For a renamed card, the next
;; `decklet-tts-edge-sync' regenerates it.

;;; Code:

(require 'decklet)
(require 'decklet-audio)

(defgroup decklet-tts-edge nil
  "Edge TTS audio generation for Decklet."
  :group 'decklet)

(defcustom decklet-tts-edge-audio-directory "audio/tts-edge"
  "Directory for Edge TTS audio, keyed by card id.
A relative name is resolved against `decklet-directory'."
  :type 'directory
  :group 'decklet-tts-edge)

(defcustom decklet-tts-edge-lead-in ", "
  "Prefix added before each generated word."
  :type 'string
  :group 'decklet-tts-edge)

(defcustom decklet-tts-edge-display-log t
  "Whether long-running commands pop up the log buffer."
  :type 'boolean
  :group 'decklet-tts-edge)

(defconst decklet-tts-edge--project-directory
  (file-name-directory (or load-file-name (locate-library "decklet-tts-edge") default-directory))
  "Directory containing the decklet-tts-edge Python project.")

(defvar decklet-tts-edge--buffer-name "*Decklet Edge TTS*"
  "Buffer used to capture subprocess output.")

;; Running the CLI

(defun decklet-tts-edge--append-log (buffer line)
  "Append LINE to BUFFER with a timestamp, if BUFFER is still live."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (goto-char (point-max))
      (unless (bolp)
        (insert "\n"))
      (insert (format-time-string "[%Y-%m-%d %H:%M:%S] ") line "\n"))))

(defun decklet-tts-edge--display-log (buffer)
  "Display BUFFER and keep its window scrolled to incoming output."
  (when decklet-tts-edge-display-log
    ;; Must be set before `display-buffer' so the window follows new output.
    (with-current-buffer buffer
      (setq-local window-point-insertion-type t))
    (when-let* ((window (display-buffer buffer)))
      (with-selected-window window
        (goto-char (point-max))))))

(defun decklet-tts-edge--start (name args success-message &optional show-log)
  "Run uv with ARGS as process NAME, reporting SUCCESS-MESSAGE on exit 0.
With SHOW-LOG, display the log buffer while the command runs."
  (let ((default-directory (file-name-as-directory
                            (expand-file-name decklet-tts-edge--project-directory)))
        (buffer (get-buffer-create decklet-tts-edge--buffer-name))
        (active-process (get-process name)))
    (when (and active-process (process-live-p active-process))
      (user-error "%s is already running" name))
    (decklet-tts-edge--append-log
     buffer (format "Start: uv %s" (string-join args " ")))
    (let ((process (apply #'start-process name buffer "uv" args)))
      (set-process-query-on-exit-flag process nil)
      (when show-log
        (decklet-tts-edge--display-log buffer))
      (set-process-sentinel
       process
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (let ((code (process-exit-status proc)))
             (decklet-tts-edge--append-log buffer (format "Done: exit code %d" code))
             (if (= code 0)
                 (message "%s" success-message)
               (message "%s failed (code %d)" name code)
               (when (buffer-live-p buffer)
                 (display-buffer buffer)))))))
      process)))

;; Audio files

(defun decklet-tts-edge-audio-dir ()
  "Return the Edge TTS audio directory."
  (expand-file-name decklet-tts-edge-audio-directory decklet-directory))

(defun decklet-tts-edge-audio-path (card-id)
  "Return the Edge TTS audio path for CARD-ID."
  (expand-file-name (format "%d.mp3" card-id) (decklet-tts-edge-audio-dir)))

(defun decklet-tts-edge-audio-resolver (card-id _word)
  "Return the Edge TTS audio path for CARD-ID."
  (decklet-tts-edge-audio-path card-id))

;; Depth 90 lets resolvers added at the default depth run first.
(add-hook 'decklet-audio-resolver-functions
          #'decklet-tts-edge-audio-resolver 90)

;; Card lifecycle

(defun decklet-tts-edge--on-cards-changed (events)
  "Move the audio file of each card in EVENTS to the trash."
  (let ((delete-by-moving-to-trash t))
    (dolist (event events)
      (let ((path (decklet-tts-edge-audio-path (plist-get event :card-id))))
        ;; Trashing a missing file signals.
        (when (file-exists-p path)
          (delete-file path t))))))

(add-hook 'decklet-cards-deleted-functions #'decklet-tts-edge--on-cards-changed)
(add-hook 'decklet-cards-renamed-functions #'decklet-tts-edge--on-cards-changed)

;; Commands

;;;###autoload
(defun decklet-tts-edge-install ()
  "Create or update the Python environment with `uv sync'."
  (interactive)
  (unless (executable-find "uv")
    (user-error "Executable uv not found on PATH"))
  (decklet-tts-edge--start
   "decklet-tts-edge-install"
   (list "sync")
   "Decklet edge-tts install finished"
   t)
  (message "Decklet edge-tts install started..."))

;;;###autoload
(defun decklet-tts-edge-sync (&optional dry-run)
  "Sync local edge-tts cache with current Decklet DB.
With prefix argument DRY-RUN, report changes without writing files."
  (interactive "P")
  (decklet-tts-edge--start
   "decklet-tts-edge-sync"
   (append (list "run" "decklet-tts-edge"
                 "--sync"
                 "--db" (decklet-db-file)
                 "--out-dir" (decklet-tts-edge-audio-dir)
                 "--lead-in" decklet-tts-edge-lead-in)
           (when dry-run
             (list "--dry-run")))
   (if dry-run
       "Decklet edge-tts sync preview finished"
     "Decklet edge-tts sync finished")
   t)
  (message "Decklet edge-tts sync started%s..." (if dry-run " (dry-run)" "")))

;;;###autoload
(defun decklet-tts-edge-regenerate-word (&optional word text)
  "Regenerate pronunciation audio for WORD.
When TEXT is empty, use WORD as spoken text."
  (interactive)
  (let* ((word (or word (decklet-prompt-word "Word: ")))
         (card-id (decklet-with-db
                    (or (decklet-get-card-id-by-word word)
                        (user-error "No Decklet card for \"%s\"" word))))
         (text (string-trim
                (or text
                    (read-string
                     (format "Spoken text for %s (empty for literal): " word))))))
    (decklet-tts-edge--start
     (format "decklet-tts-edge-generate-%s" word)
     (append (list "run" "decklet-tts-edge"
                   "--card-id" (number-to-string card-id)
                   "--word" word
                   "--out-dir" (decklet-tts-edge-audio-dir)
                   "--overwrite"
                   "--lead-in" decklet-tts-edge-lead-in)
             (unless (string-empty-p text)
               (list "--text" text)))
     (format "Regenerated edge-tts audio for %s" word))
    (message "Regenerating edge-tts audio for %s..." word)))

(provide 'decklet-tts-edge)

;;; decklet-tts-edge.el ends here

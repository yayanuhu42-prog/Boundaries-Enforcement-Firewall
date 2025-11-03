;; Meeting DDoS Mitigator
;; Identifies back-to-back invites and returns 429 Too Many Meetings
;; This contract prevents meeting overload by tracking and rate-limiting calendar invitations

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-calendar-not-found (err u201))
(define-constant err-calendar-exists (err u202))
(define-constant err-invalid-threshold (err u203))
(define-constant err-meeting-limit-exceeded (err u204))
(define-constant err-invalid-time-window (err u205))
(define-constant err-calendar-locked (err u206))

;; Default settings
(define-constant default-meeting-limit u5)
(define-constant default-time-window u10) ;; blocks
(define-constant default-back-to-back-limit u2)

;; Response codes
(define-constant status-ok u200)
(define-constant status-too-many-meetings u429)

;; Data Variables
(define-data-var global-calendar-count uint u0)
(define-data-var total-meetings-tracked uint u0)

;; Data Maps
;; Calendar registry for users
(define-map calendars
  { calendar-id: uint }
  {
    owner: principal,
    name: (string-ascii 50),
    meeting-limit: uint,
    time-window: uint,
    back-to-back-limit: uint,
    total-meetings: uint,
    blocked-meetings: uint,
    is-locked: bool,
    created-at: uint
  }
)

;; Meeting invitations tracking
(define-map meetings
  { calendar-id: uint, meeting-id: uint }
  {
    title: (string-ascii 100),
    organizer: principal,
    scheduled-at: uint,
    accepted: bool,
    blocked: bool,
    block-reason: (string-ascii 100)
  }
)

;; Track meeting count per calendar
(define-map calendar-meeting-count
  { calendar-id: uint }
  { count: uint }
)

;; Track meetings in time window for rate limiting
(define-map time-window-meetings
  { calendar-id: uint, window-start: uint }
  { meeting-count: uint }
)

;; User calendar ownership
(define-map user-calendars
  { user: principal }
  { calendar-id: uint, active: bool }
)

;; Read-only functions

;; Get calendar details
(define-read-only (get-calendar (calendar-id uint))
  (map-get? calendars { calendar-id: calendar-id })
)

;; Get meeting details
(define-read-only (get-meeting (calendar-id uint) (meeting-id uint))
  (map-get? meetings { calendar-id: calendar-id, meeting-id: meeting-id })
)

;; Get total calendar count
(define-read-only (get-calendar-count)
  (ok (var-get global-calendar-count))
)

;; Get total meetings tracked
(define-read-only (get-total-meetings)
  (ok (var-get total-meetings-tracked))
)

;; Get meeting count for calendar
(define-read-only (get-meeting-count (calendar-id uint))
  (match (map-get? calendar-meeting-count { calendar-id: calendar-id })
    count-data (ok (get count count-data))
    (ok u0)
  )
)

;; Check if calendar would accept new meeting
(define-read-only (can-accept-meeting (calendar-id uint) (window-start uint))
  (match (map-get? calendars { calendar-id: calendar-id })
    calendar
      (let
        (
          (current-window-count (default-to { meeting-count: u0 } 
            (map-get? time-window-meetings { calendar-id: calendar-id, window-start: window-start })))
        )
        (ok (< (get meeting-count current-window-count) (get meeting-limit calendar)))
      )
    (err err-calendar-not-found)
  )
)

;; Get meetings in current window
(define-read-only (get-window-meeting-count (calendar-id uint) (window-start uint))
  (match (map-get? time-window-meetings { calendar-id: calendar-id, window-start: window-start })
    window-data (ok (get meeting-count window-data))
    (ok u0)
  )
)

;; Check if calendar owner
(define-read-only (is-calendar-owner (calendar-id uint) (user principal))
  (match (map-get? calendars { calendar-id: calendar-id })
    calendar (ok (is-eq (get owner calendar) user))
    (err err-calendar-not-found)
  )
)

;; Get calendar statistics
(define-read-only (get-calendar-stats (calendar-id uint))
  (match (map-get? calendars { calendar-id: calendar-id })
    calendar
      (ok {
        total-meetings: (get total-meetings calendar),
        blocked-meetings: (get blocked-meetings calendar),
        acceptance-rate: (if (> (get total-meetings calendar) u0)
          (/ (* (- (get total-meetings calendar) (get blocked-meetings calendar)) u100) (get total-meetings calendar))
          u100
        )
      })
    (err err-calendar-not-found)
  )
)

;; Public functions

;; Register a new calendar
(define-public (register-calendar (name (string-ascii 50)))
  (let
    (
      (calendar-id (+ (var-get global-calendar-count) u1))
      (existing-calendar (map-get? user-calendars { user: tx-sender }))
    )
    ;; Validate input
    (asserts! (> (len name) u0) (err err-invalid-threshold))
    
    ;; Create calendar
    (map-set calendars
      { calendar-id: calendar-id }
      {
        owner: tx-sender,
        name: name,
        meeting-limit: default-meeting-limit,
        time-window: default-time-window,
        back-to-back-limit: default-back-to-back-limit,
        total-meetings: u0,
        blocked-meetings: u0,
        is-locked: false,
        created-at: stacks-block-height
      }
    )
    
    ;; Initialize meeting count
    (map-set calendar-meeting-count
      { calendar-id: calendar-id }
      { count: u0 }
    )
    
    ;; Map user to calendar
    (map-set user-calendars
      { user: tx-sender }
      { calendar-id: calendar-id, active: true }
    )
    
    ;; Increment global counter
    (var-set global-calendar-count calendar-id)
    
    (ok calendar-id)
  )
)

;; Schedule a new meeting
(define-public (schedule-meeting (calendar-id uint) (title (string-ascii 100)) (organizer principal))
  (let
    (
      (calendar (unwrap! (map-get? calendars { calendar-id: calendar-id }) (err err-calendar-not-found)))
      (current-count (default-to { count: u0 } (map-get? calendar-meeting-count { calendar-id: calendar-id })))
      (new-meeting-id (+ (get count current-count) u1))
      (window-start (/ stacks-block-height (get time-window calendar)))
      (current-window (default-to { meeting-count: u0 } 
        (map-get? time-window-meetings { calendar-id: calendar-id, window-start: window-start })))
      (new-window-count (+ (get meeting-count current-window) u1))
      (is-over-limit (>= new-window-count (get meeting-limit calendar)))
    )
    ;; Check if calendar is locked
    (asserts! (not (get is-locked calendar)) (err err-calendar-locked))
    
    ;; Determine if meeting should be blocked
    (let
      (
        (blocked is-over-limit)
        (reason (if is-over-limit "429 Too Many Meetings" "Accepted"))
      )
      ;; Record the meeting
      (map-set meetings
        { calendar-id: calendar-id, meeting-id: new-meeting-id }
        {
          title: title,
          organizer: organizer,
          scheduled-at: stacks-block-height,
          accepted: (not blocked),
          blocked: blocked,
          block-reason: reason
        }
      )
      
      ;; Update meeting count
      (map-set calendar-meeting-count
        { calendar-id: calendar-id }
        { count: new-meeting-id }
      )
      
      ;; Update time window tracking
      (map-set time-window-meetings
        { calendar-id: calendar-id, window-start: window-start }
        { meeting-count: new-window-count }
      )
      
      ;; Update calendar statistics
      (map-set calendars
        { calendar-id: calendar-id }
        (merge calendar {
          total-meetings: (+ (get total-meetings calendar) u1),
          blocked-meetings: (if blocked (+ (get blocked-meetings calendar) u1) (get blocked-meetings calendar))
        })
      )
      
      ;; Update global counter
      (var-set total-meetings-tracked (+ (var-get total-meetings-tracked) u1))
      
      ;; Return status
      (if blocked
        (ok { meeting-id: new-meeting-id, status: status-too-many-meetings, message: "429 Too Many Meetings" })
        (ok { meeting-id: new-meeting-id, status: status-ok, message: "Meeting scheduled successfully" })
      )
    )
  )
)

;; Update meeting limit (owner only)
(define-public (update-meeting-limit (calendar-id uint) (new-limit uint))
  (let
    (
      (calendar (unwrap! (map-get? calendars { calendar-id: calendar-id }) (err err-calendar-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner calendar) tx-sender) (err err-owner-only))
    
    ;; Validate limit
    (asserts! (> new-limit u0) (err err-invalid-threshold))
    
    ;; Update limit
    (map-set calendars
      { calendar-id: calendar-id }
      (merge calendar { meeting-limit: new-limit })
    )
    
    (ok true)
  )
)

;; Update time window (owner only)
(define-public (update-time-window (calendar-id uint) (new-window uint))
  (let
    (
      (calendar (unwrap! (map-get? calendars { calendar-id: calendar-id }) (err err-calendar-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner calendar) tx-sender) (err err-owner-only))
    
    ;; Validate window
    (asserts! (> new-window u0) (err err-invalid-time-window))
    
    ;; Update window
    (map-set calendars
      { calendar-id: calendar-id }
      (merge calendar { time-window: new-window })
    )
    
    (ok true)
  )
)

;; Lock calendar to block all meetings (owner only)
(define-public (lock-calendar (calendar-id uint))
  (let
    (
      (calendar (unwrap! (map-get? calendars { calendar-id: calendar-id }) (err err-calendar-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner calendar) tx-sender) (err err-owner-only))
    
    ;; Lock calendar
    (map-set calendars
      { calendar-id: calendar-id }
      (merge calendar { is-locked: true })
    )
    
    (ok true)
  )
)

;; Unlock calendar (owner only)
(define-public (unlock-calendar (calendar-id uint))
  (let
    (
      (calendar (unwrap! (map-get? calendars { calendar-id: calendar-id }) (err err-calendar-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner calendar) tx-sender) (err err-owner-only))
    
    ;; Unlock calendar
    (map-set calendars
      { calendar-id: calendar-id }
      (merge calendar { is-locked: false })
    )
    
    (ok true)
  )
)

;; Reset calendar statistics (owner only)
(define-public (reset-calendar-stats (calendar-id uint))
  (let
    (
      (calendar (unwrap! (map-get? calendars { calendar-id: calendar-id }) (err err-calendar-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner calendar) tx-sender) (err err-owner-only))
    
    ;; Reset statistics
    (map-set calendars
      { calendar-id: calendar-id }
      (merge calendar { total-meetings: u0, blocked-meetings: u0 })
    )
    
    (ok true)
  )
)

;; title: meeting-ddos-mitigator
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;


;; Scope Creep Intrusion Preventer
;; Auto-replies with 'Let's revisit in Q4' after 2.3 extra requirements
;; This contract tracks project requirements and prevents scope creep by enforcing limits

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-project-not-found (err u101))
(define-constant err-project-exists (err u102))
(define-constant err-invalid-threshold (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-project-frozen (err u105))

;; Default threshold for triggering auto-response
(define-constant default-threshold u3)

;; Data Variables
(define-data-var global-project-count uint u0)
(define-data-var auto-response-message (string-ascii 100) "Let's revisit in Q4")

;; Data Maps
;; Project registry with owner and metadata
(define-map projects
  { project-id: uint }
  {
    owner: principal,
    name: (string-ascii 50),
    initial-requirements: uint,
    additional-requirements: uint,
    threshold: uint,
    is-frozen: bool,
    created-at: uint
  }
)

;; Track individual requirement additions
(define-map requirement-history
  { project-id: uint, requirement-id: uint }
  {
    description: (string-ascii 200),
    added-by: principal,
    added-at: uint,
    blocked: bool
  }
)

;; Track requirement count per project
(define-map project-requirement-count
  { project-id: uint }
  { count: uint }
)

;; User project ownership mapping
(define-map user-projects
  { user: principal, project-id: uint }
  { active: bool }
)

;; Read-only functions

;; Get project details
(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

;; Get requirement from history
(define-read-only (get-requirement (project-id uint) (requirement-id uint))
  (map-get? requirement-history { project-id: project-id, requirement-id: requirement-id })
)

;; Get total project count
(define-read-only (get-project-count)
  (ok (var-get global-project-count))
)

;; Get auto-response message
(define-read-only (get-auto-response)
  (ok (var-get auto-response-message))
)

;; Check if project is over threshold
(define-read-only (is-over-threshold (project-id uint))
  (match (map-get? projects { project-id: project-id })
    project (ok (>= (get additional-requirements project) (get threshold project)))
    (err err-project-not-found)
  )
)

;; Get requirement count for project
(define-read-only (get-requirement-count (project-id uint))
  (match (map-get? project-requirement-count { project-id: project-id })
    count-data (ok (get count count-data))
    (ok u0)
  )
)

;; Check if user owns project
(define-read-only (is-project-owner (project-id uint) (user principal))
  (match (map-get? projects { project-id: project-id })
    project (ok (is-eq (get owner project) user))
    (err err-project-not-found)
  )
)

;; Public functions

;; Register a new project
(define-public (register-project (name (string-ascii 50)) (initial-requirements uint))
  (let
    (
      (project-id (+ (var-get global-project-count) u1))
    )
    ;; Validate inputs
    (asserts! (> (len name) u0) (err err-invalid-threshold))
    
    ;; Create project
    (map-set projects
      { project-id: project-id }
      {
        owner: tx-sender,
        name: name,
        initial-requirements: initial-requirements,
        additional-requirements: u0,
        threshold: default-threshold,
        is-frozen: false,
        created-at: stacks-block-height
      }
    )
    
    ;; Initialize requirement count
    (map-set project-requirement-count
      { project-id: project-id }
      { count: u0 }
    )
    
    ;; Map user to project
    (map-set user-projects
      { user: tx-sender, project-id: project-id }
      { active: true }
    )
    
    ;; Increment global counter
    (var-set global-project-count project-id)
    
    (ok project-id)
  )
)

;; Add a new requirement to project
(define-public (add-requirement (project-id uint) (description (string-ascii 200)))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) (err err-project-not-found)))
      (current-count (default-to { count: u0 } (map-get? project-requirement-count { project-id: project-id })))
      (new-requirement-id (+ (get count current-count) u1))
      (new-additional-count (+ (get additional-requirements project) u1))
      (is-blocked (>= new-additional-count (get threshold project)))
    )
    ;; Check if project is frozen
    (asserts! (not (get is-frozen project)) (err err-project-frozen))
    
    ;; Record the requirement
    (map-set requirement-history
      { project-id: project-id, requirement-id: new-requirement-id }
      {
        description: description,
        added-by: tx-sender,
        added-at: stacks-block-height,
        blocked: is-blocked
      }
    )
    
    ;; Update requirement count
    (map-set project-requirement-count
      { project-id: project-id }
      { count: new-requirement-id }
    )
    
    ;; Update project additional requirements
    (map-set projects
      { project-id: project-id }
      (merge project { additional-requirements: new-additional-count })
    )
    
    ;; Return status
    (if is-blocked
      (ok { requirement-id: new-requirement-id, blocked: true, message: (var-get auto-response-message) })
      (ok { requirement-id: new-requirement-id, blocked: false, message: "Requirement accepted" })
    )
  )
)

;; Update project threshold (owner only)
(define-public (update-threshold (project-id uint) (new-threshold uint))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) (err err-project-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner project) tx-sender) (err err-owner-only))
    
    ;; Validate threshold
    (asserts! (> new-threshold u0) (err err-invalid-threshold))
    
    ;; Update threshold
    (map-set projects
      { project-id: project-id }
      (merge project { threshold: new-threshold })
    )
    
    (ok true)
  )
)

;; Freeze project to prevent new requirements (owner only)
(define-public (freeze-project (project-id uint))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) (err err-project-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner project) tx-sender) (err err-owner-only))
    
    ;; Freeze project
    (map-set projects
      { project-id: project-id }
      (merge project { is-frozen: true })
    )
    
    (ok true)
  )
)

;; Unfreeze project (owner only)
(define-public (unfreeze-project (project-id uint))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) (err err-project-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner project) tx-sender) (err err-owner-only))
    
    ;; Unfreeze project
    (map-set projects
      { project-id: project-id }
      (merge project { is-frozen: false })
    )
    
    (ok true)
  )
)

;; Reset additional requirements counter (owner only)
(define-public (reset-requirements (project-id uint))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) (err err-project-not-found)))
    )
    ;; Verify ownership
    (asserts! (is-eq (get owner project) tx-sender) (err err-owner-only))
    
    ;; Reset counter
    (map-set projects
      { project-id: project-id }
      (merge project { additional-requirements: u0 })
    )
    
    (ok true)
  )
)

;; Update auto-response message (contract owner only)
(define-public (update-auto-response (new-message (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) (err err-owner-only))
    (asserts! (> (len new-message) u0) (err err-invalid-threshold))
    (var-set auto-response-message new-message)
    (ok true)
  )
)

;; title: scope-creep-intrusion-preventer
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


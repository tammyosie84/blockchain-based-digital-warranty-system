;; claim-contract
;; Smart contract to automate and validate warranty claims

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_OWNER_ONLY (err u200))
(define-constant ERR_NOT_FOUND (err u201))
(define-constant ERR_ALREADY_EXISTS (err u202))
(define-constant ERR_UNAUTHORIZED (err u203))
(define-constant ERR_INVALID_STATUS (err u204))
(define-constant ERR_CLAIM_EXPIRED (err u205))
(define-constant ERR_WARRANTY_EXPIRED (err u206))
(define-constant ERR_INVALID_CLAIM (err u207))
(define-constant ERR_CLAIM_PROCESSING (err u208))
(define-constant ERR_INSUFFICIENT_FUNDS (err u209))

;; Claim statuses
(define-constant STATUS_PENDING "pending")
(define-constant STATUS_INVESTIGATING "investigating")
(define-constant STATUS_APPROVED "approved")
(define-constant STATUS_REJECTED "rejected")
(define-constant STATUS_COMPLETED "completed")
(define-constant STATUS_CANCELLED "cancelled")

;; Data Variables
(define-data-var claim-counter uint u0)
(define-data-var contract-paused bool false)
(define-data-var max-claim-processing-time uint u2592000) ;; 30 days in seconds

;; Data Maps
(define-map warranty-claims
    { claim-id: uint }
    {
        warranty-id: uint,
        claimant: principal,
        issue-description: (string-ascii 512),
        claim-type: (string-ascii 32),
        submission-date: uint,
        status: (string-ascii 20),
        assigned-inspector: (optional principal),
        resolution-notes: (optional (string-ascii 512)),
        claim-amount: uint,
        approved-amount: uint,
        evidence-hash: (optional (buff 32)),
        processing-deadline: uint
    }
)

(define-map user-claims
    { user: principal }
    { claim-ids: (list 50 uint) }
)

(define-map warranty-claim-history
    { warranty-id: uint }
    { claim-ids: (list 20 uint) }
)

(define-map authorized-inspectors
    { inspector: principal }
    { authorized: bool, specialization: (string-ascii 64) }
)

(define-map claim-evidence
    { claim-id: uint }
    {
        evidence-count: uint,
        evidence-hashes: (list 10 (buff 32)),
        submission-dates: (list 10 uint)
    }
)

(define-map claim-settlements
    { claim-id: uint }
    {
        settlement-amount: uint,
        settlement-date: uint,
        settlement-method: (string-ascii 32),
        recipient: principal
    }
)

;; Public Functions

;; Submit a warranty claim
(define-public (submit-claim
    (warranty-id uint)
    (issue-description (string-ascii 512))
    (claim-type (string-ascii 32))
    (claim-amount uint)
    (evidence-hash (optional (buff 32))))
    (let (
        (claim-id (+ (var-get claim-counter) u1))
        (current-time stacks-block-height)
        (processing-deadline (+ current-time (var-get max-claim-processing-time)))
    )
        ;; Check if contract is not paused
        (asserts! (not (var-get contract-paused)) (err u210))
        ;; Validate claim amount (must be greater than 0 and less than reasonable limit)
        (asserts! (and (> claim-amount u0) (<= claim-amount u1000000)) ERR_INVALID_CLAIM)
        ;; Validate claim type
        (asserts! (or (is-eq claim-type "defect") (is-eq claim-type "damage") (is-eq claim-type "malfunction")) ERR_INVALID_CLAIM)
        
        ;; Create claim record
        (map-set warranty-claims
            { claim-id: claim-id }
            {
                warranty-id: warranty-id,
                claimant: tx-sender,
                issue-description: issue-description,
                claim-type: claim-type,
                submission-date: current-time,
                status: STATUS_PENDING,
                assigned-inspector: none,
                resolution-notes: none,
                claim-amount: claim-amount,
                approved-amount: u0,
                evidence-hash: evidence-hash,
                processing-deadline: processing-deadline
            }
        )
        
        ;; Add to user claims
        (let (
            (current-claims (default-to (list) (get claim-ids (map-get? user-claims { user: tx-sender }))))
        )
            (map-set user-claims
                { user: tx-sender }
                { claim-ids: (unwrap-panic (as-max-len? (append current-claims claim-id) u50)) }
            )
        )
        
        ;; Add to warranty claim history
        (let (
            (warranty-claim-list (default-to (list) (get claim-ids (map-get? warranty-claim-history { warranty-id: warranty-id }))))
        )
            (map-set warranty-claim-history
                { warranty-id: warranty-id }
                { claim-ids: (unwrap-panic (as-max-len? (append warranty-claim-list claim-id) u20)) }
            )
        )
        
        ;; Initialize evidence record if provided
        (match evidence-hash
            hash (map-set claim-evidence
                { claim-id: claim-id }
                {
                    evidence-count: u1,
                    evidence-hashes: (list hash),
                    submission-dates: (list current-time)
                }
            )
            (map-set claim-evidence
                { claim-id: claim-id }
                {
                    evidence-count: u0,
                    evidence-hashes: (list),
                    submission-dates: (list)
                }
            )
        )
        
        ;; Update claim counter
        (var-set claim-counter claim-id)
        
        (ok claim-id)
    )
)

;; Assign inspector to claim (authorized inspectors only)
(define-public (assign-inspector (claim-id uint))
    (let (
        (claim-data (unwrap! (map-get? warranty-claims { claim-id: claim-id }) ERR_NOT_FOUND))
    )
        ;; Check if sender is authorized inspector
        (asserts! (default-to false (get authorized (map-get? authorized-inspectors { inspector: tx-sender }))) ERR_UNAUTHORIZED)
        ;; Check if claim is in pending status
        (asserts! (is-eq (get status claim-data) STATUS_PENDING) ERR_INVALID_STATUS)
        ;; Check if no inspector is already assigned
        (asserts! (is-none (get assigned-inspector claim-data)) ERR_ALREADY_EXISTS)
        
        ;; Assign inspector and update status
        (map-set warranty-claims
            { claim-id: claim-id }
            (merge claim-data {
                assigned-inspector: (some tx-sender),
                status: STATUS_INVESTIGATING
            })
        )
        
        (ok true)
    )
)

;; Process claim (inspector only)
(define-public (process-claim 
    (claim-id uint) 
    (new-status (string-ascii 20))
    (resolution-notes (string-ascii 512))
    (approved-amount uint))
    (let (
        (claim-data (unwrap! (map-get? warranty-claims { claim-id: claim-id }) ERR_NOT_FOUND))
        (assigned-inspector (unwrap! (get assigned-inspector claim-data) ERR_UNAUTHORIZED))
    )
        ;; Check if sender is the assigned inspector
        (asserts! (is-eq tx-sender assigned-inspector) ERR_UNAUTHORIZED)
        ;; Check if claim is being investigated
        (asserts! (is-eq (get status claim-data) STATUS_INVESTIGATING) ERR_INVALID_STATUS)
        ;; Validate new status
        (asserts! (or (is-eq new-status STATUS_APPROVED) (is-eq new-status STATUS_REJECTED)) ERR_INVALID_STATUS)
        ;; If approved, validate amount
        (if (is-eq new-status STATUS_APPROVED)
            (asserts! (and (> approved-amount u0) (<= approved-amount (get claim-amount claim-data))) ERR_INVALID_CLAIM)
            true
        )
        
        ;; Update claim
        (map-set warranty-claims
            { claim-id: claim-id }
            (merge claim-data {
                status: new-status,
                resolution-notes: (some resolution-notes),
                approved-amount: (if (is-eq new-status STATUS_APPROVED) approved-amount u0)
            })
        )
        
        (ok true)
    )
)

;; Complete claim settlement (contract owner only)
(define-public (settle-claim 
    (claim-id uint)
    (settlement-method (string-ascii 32)))
    (let (
        (claim-data (unwrap! (map-get? warranty-claims { claim-id: claim-id }) ERR_NOT_FOUND))
        (current-time stacks-block-height)
    )
        ;; Check if sender is contract owner
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_OWNER_ONLY)
        ;; Check if claim is approved
        (asserts! (is-eq (get status claim-data) STATUS_APPROVED) ERR_INVALID_STATUS)
        ;; Check if approved amount is greater than 0
        (asserts! (> (get approved-amount claim-data) u0) ERR_INVALID_CLAIM)
        
        ;; Record settlement
        (map-set claim-settlements
            { claim-id: claim-id }
            {
                settlement-amount: (get approved-amount claim-data),
                settlement-date: current-time,
                settlement-method: settlement-method,
                recipient: (get claimant claim-data)
            }
        )
        
        ;; Update claim status to completed
        (map-set warranty-claims
            { claim-id: claim-id }
            (merge claim-data { status: STATUS_COMPLETED })
        )
        
        (ok true)
    )
)

;; Cancel claim (claimant or contract owner only)
(define-public (cancel-claim (claim-id uint))
    (let (
        (claim-data (unwrap! (map-get? warranty-claims { claim-id: claim-id }) ERR_NOT_FOUND))
    )
        ;; Check authorization (claimant or contract owner)
        (asserts! (or (is-eq tx-sender (get claimant claim-data)) (is-eq tx-sender CONTRACT_OWNER)) ERR_UNAUTHORIZED)
        ;; Check if claim can be cancelled (not completed or rejected)
        (asserts! (and (not (is-eq (get status claim-data) STATUS_COMPLETED)) 
                      (not (is-eq (get status claim-data) STATUS_REJECTED))) ERR_INVALID_STATUS)
        
        ;; Update claim status
        (map-set warranty-claims
            { claim-id: claim-id }
            (merge claim-data { status: STATUS_CANCELLED })
        )
        
        (ok true)
    )
)

;; Add evidence to claim (claimant only)
(define-public (add-evidence (claim-id uint) (evidence-hash (buff 32)))
    (let (
        (claim-data (unwrap! (map-get? warranty-claims { claim-id: claim-id }) ERR_NOT_FOUND))
        (evidence-data (default-to 
            { evidence-count: u0, evidence-hashes: (list), submission-dates: (list) }
            (map-get? claim-evidence { claim-id: claim-id })
        ))
        (current-time stacks-block-height)
    )
        ;; Check if sender is claimant
        (asserts! (is-eq tx-sender (get claimant claim-data)) ERR_UNAUTHORIZED)
        ;; Check if claim is not completed or rejected
        (asserts! (and (not (is-eq (get status claim-data) STATUS_COMPLETED))
                      (not (is-eq (get status claim-data) STATUS_REJECTED))) ERR_INVALID_STATUS)
        ;; Check evidence limit
        (asserts! (< (get evidence-count evidence-data) u10) (err u211))
        
        ;; Add evidence
        (map-set claim-evidence
            { claim-id: claim-id }
            {
                evidence-count: (+ (get evidence-count evidence-data) u1),
                evidence-hashes: (unwrap-panic (as-max-len? (append (get evidence-hashes evidence-data) evidence-hash) u10)),
                submission-dates: (unwrap-panic (as-max-len? (append (get submission-dates evidence-data) current-time) u10))
            }
        )
        
        (ok true)
    )
)

;; Authorize inspector (contract owner only)
(define-public (authorize-inspector (inspector principal) (specialization (string-ascii 64)))
    (begin
        ;; Check if sender is contract owner
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_OWNER_ONLY)
        
        ;; Authorize inspector
        (map-set authorized-inspectors
            { inspector: inspector }
            { authorized: true, specialization: specialization }
        )
        
        (ok true)
    )
)

;; Revoke inspector authorization (contract owner only)
(define-public (revoke-inspector (inspector principal))
    (begin
        ;; Check if sender is contract owner
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_OWNER_ONLY)
        
        ;; Revoke inspector
        (map-set authorized-inspectors
            { inspector: inspector }
            { authorized: false, specialization: "" }
        )
        
        (ok true)
    )
)

;; Update processing time limit (contract owner only)
(define-public (set-processing-time (new-time uint))
    (begin
        ;; Check if sender is contract owner
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_OWNER_ONLY)
        ;; Validate time (at least 1 day, max 90 days)
        (asserts! (and (>= new-time u86400) (<= new-time u7776000)) ERR_INVALID_CLAIM)
        
        ;; Update processing time
        (var-set max-claim-processing-time new-time)
        
        (ok true)
    )
)

;; Pause/unpause contract (contract owner only)
(define-public (set-contract-paused (paused bool))
    (begin
        ;; Check if sender is contract owner
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_OWNER_ONLY)
        
        ;; Set pause status
        (var-set contract-paused paused)
        
        (ok true)
    )
)

;; Read-only functions

;; Get claim details
(define-read-only (get-claim (claim-id uint))
    (map-get? warranty-claims { claim-id: claim-id })
)

;; Get user claims
(define-read-only (get-user-claims (user principal))
    (map-get? user-claims { user: user })
)

;; Get warranty claim history
(define-read-only (get-warranty-claims (warranty-id uint))
    (map-get? warranty-claim-history { warranty-id: warranty-id })
)

;; Get claim evidence
(define-read-only (get-claim-evidence (claim-id uint))
    (map-get? claim-evidence { claim-id: claim-id })
)

;; Get claim settlement
(define-read-only (get-claim-settlement (claim-id uint))
    (map-get? claim-settlements { claim-id: claim-id })
)

;; Check if inspector is authorized
(define-read-only (is-inspector-authorized (inspector principal))
    (default-to false (get authorized (map-get? authorized-inspectors { inspector: inspector })))
)

;; Get inspector details
(define-read-only (get-inspector-details (inspector principal))
    (map-get? authorized-inspectors { inspector: inspector })
)

;; Check if claim is overdue
(define-read-only (is-claim-overdue (claim-id uint))
    (match (map-get? warranty-claims { claim-id: claim-id })
        claim-data
        (and
            (or (is-eq (get status claim-data) STATUS_PENDING) (is-eq (get status claim-data) STATUS_INVESTIGATING))
            (> stacks-block-height (get processing-deadline claim-data))
        )
        false
    )
)

;; Get total claims count
(define-read-only (get-claim-count)
    (var-get claim-counter)
)

;; Get processing time limit
(define-read-only (get-processing-time)
    (var-get max-claim-processing-time)
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
    (var-get contract-paused)
)


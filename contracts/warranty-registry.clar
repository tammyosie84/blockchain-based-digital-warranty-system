;; warranty-registry
;; Smart contract to register and manage warranties for purchased products

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_OWNER_ONLY (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_ALREADY_EXISTS (err u102))
(define-constant ERR_EXPIRED (err u103))
(define-constant ERR_INVALID_DURATION (err u104))
(define-constant ERR_UNAUTHORIZED (err u105))
(define-constant ERR_INVALID_PRODUCT (err u106))

;; Data Variables
(define-data-var warranty-counter uint u0)
(define-data-var contract-paused bool false)

;; Data Maps
(define-map warranties
    { warranty-id: uint }
    {
        product-id: (string-ascii 64),
        serial-number: (string-ascii 64),
        manufacturer: principal,
        owner: principal,
        purchase-date: uint,
        warranty-duration: uint,
        expiry-date: uint,
        status: (string-ascii 20),
        metadata: (string-ascii 256)
    }
)

(define-map warranty-by-serial
    { serial-number: (string-ascii 64) }
    { warranty-id: uint }
)

(define-map user-warranties
    { user: principal }
    { warranty-ids: (list 100 uint) }
)

(define-map authorized-manufacturers
    { manufacturer: principal }
    { authorized: bool }
)

(define-map product-registry
    { product-id: (string-ascii 64) }
    {
        name: (string-ascii 128),
        category: (string-ascii 64),
        manufacturer: principal,
        active: bool
    }
)

;; Public Functions

;; Register a new warranty
(define-public (register-warranty
    (product-id (string-ascii 64))
    (serial-number (string-ascii 64))
    (owner principal)
    (warranty-duration uint)
    (metadata (string-ascii 256)))
    (let (
        (warranty-id (+ (var-get warranty-counter) u1))
        (current-time stacks-block-height)
        (expiry-date (+ current-time warranty-duration))
    )
        ;; Check if contract is not paused
        (asserts! (not (var-get contract-paused)) (err u107))
        ;; Check if manufacturer is authorized
        (asserts! (default-to false (get authorized (map-get? authorized-manufacturers { manufacturer: tx-sender }))) ERR_UNAUTHORIZED)
        ;; Check if product exists
        (asserts! (is-some (map-get? product-registry { product-id: product-id })) ERR_INVALID_PRODUCT)
        ;; Check warranty duration is valid (at least 30 days, max 10 years)
        (asserts! (and (>= warranty-duration u2592000) (<= warranty-duration u315360000)) ERR_INVALID_DURATION)
        ;; Check if serial number already exists
        (asserts! (is-none (map-get? warranty-by-serial { serial-number: serial-number })) ERR_ALREADY_EXISTS)
        
        ;; Insert warranty record
        (map-set warranties
            { warranty-id: warranty-id }
            {
                product-id: product-id,
                serial-number: serial-number,
                manufacturer: tx-sender,
                owner: owner,
                purchase-date: current-time,
                warranty-duration: warranty-duration,
                expiry-date: expiry-date,
                status: "active",
                metadata: metadata
            }
        )
        
        ;; Map serial number to warranty ID
        (map-set warranty-by-serial
            { serial-number: serial-number }
            { warranty-id: warranty-id }
        )
        
        ;; Add to user warranties
        (let (
            (current-warranties (default-to (list) (get warranty-ids (map-get? user-warranties { user: owner }))))
        )
            (map-set user-warranties
                { user: owner }
                { warranty-ids: (unwrap-panic (as-max-len? (append current-warranties warranty-id) u100)) }
            )
        )
        
        ;; Update warranty counter
        (var-set warranty-counter warranty-id)
        
        (ok warranty-id)
    )
)

;; Transfer warranty ownership
(define-public (transfer-warranty (warranty-id uint) (new-owner principal))
    (let (
        (warranty-data (unwrap! (map-get? warranties { warranty-id: warranty-id }) ERR_NOT_FOUND))
        (current-owner (get owner warranty-data))
    )
        ;; Check if sender is current owner
        (asserts! (is-eq tx-sender current-owner) ERR_UNAUTHORIZED)
        ;; Check if warranty is not expired
        (asserts! (> (get expiry-date warranty-data) stacks-block-height) ERR_EXPIRED)
        ;; Check if warranty is active
        (asserts! (is-eq (get status warranty-data) "active") (err u108))
        
        ;; Update warranty owner
        (map-set warranties
            { warranty-id: warranty-id }
            (merge warranty-data { owner: new-owner })
        )
        
        ;; Update user warranties for new owner
        (let (
            (new-owner-warranties (default-to (list) (get warranty-ids (map-get? user-warranties { user: new-owner }))))
        )
            (map-set user-warranties
                { user: new-owner }
                { warranty-ids: (unwrap-panic (as-max-len? (append new-owner-warranties warranty-id) u100)) }
            )
        )
        
        (ok true)
    )
)

;; Update warranty status (manufacturer only)
(define-public (update-warranty-status (warranty-id uint) (new-status (string-ascii 20)))
    (let (
        (warranty-data (unwrap! (map-get? warranties { warranty-id: warranty-id }) ERR_NOT_FOUND))
    )
        ;; Check if sender is the manufacturer
        (asserts! (is-eq tx-sender (get manufacturer warranty-data)) ERR_UNAUTHORIZED)
        
        ;; Update warranty status
        (map-set warranties
            { warranty-id: warranty-id }
            (merge warranty-data { status: new-status })
        )
        
        (ok true)
    )
)

;; Register a new product (manufacturer only)
(define-public (register-product
    (product-id (string-ascii 64))
    (name (string-ascii 128))
    (category (string-ascii 64)))
    (begin
        ;; Check if manufacturer is authorized
        (asserts! (default-to false (get authorized (map-get? authorized-manufacturers { manufacturer: tx-sender }))) ERR_UNAUTHORIZED)
        ;; Check if product doesn't already exist
        (asserts! (is-none (map-get? product-registry { product-id: product-id })) ERR_ALREADY_EXISTS)
        
        ;; Register product
        (map-set product-registry
            { product-id: product-id }
            {
                name: name,
                category: category,
                manufacturer: tx-sender,
                active: true
            }
        )
        
        (ok true)
    )
)

;; Authorize manufacturer (contract owner only)
(define-public (authorize-manufacturer (manufacturer principal))
    (begin
        ;; Check if sender is contract owner
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_OWNER_ONLY)
        
        ;; Authorize manufacturer
        (map-set authorized-manufacturers
            { manufacturer: manufacturer }
            { authorized: true }
        )
        
        (ok true)
    )
)

;; Revoke manufacturer authorization (contract owner only)
(define-public (revoke-manufacturer (manufacturer principal))
    (begin
        ;; Check if sender is contract owner
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_OWNER_ONLY)
        
        ;; Revoke manufacturer
        (map-set authorized-manufacturers
            { manufacturer: manufacturer }
            { authorized: false }
        )
        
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

;; Get warranty details by ID
(define-read-only (get-warranty (warranty-id uint))
    (map-get? warranties { warranty-id: warranty-id })
)

;; Get warranty by serial number
(define-read-only (get-warranty-by-serial (serial-number (string-ascii 64)))
    (match (map-get? warranty-by-serial { serial-number: serial-number })
        warranty-ref (map-get? warranties { warranty-id: (get warranty-id warranty-ref) })
        none
    )
)

;; Get user warranties
(define-read-only (get-user-warranties (user principal))
    (map-get? user-warranties { user: user })
)

;; Check if warranty is valid and active
(define-read-only (is-warranty-valid (warranty-id uint))
    (match (map-get? warranties { warranty-id: warranty-id })
        warranty-data
        (and
            (is-eq (get status warranty-data) "active")
            (> (get expiry-date warranty-data) stacks-block-height)
        )
        false
    )
)

;; Get product details
(define-read-only (get-product (product-id (string-ascii 64)))
    (map-get? product-registry { product-id: product-id })
)

;; Check if manufacturer is authorized
(define-read-only (is-manufacturer-authorized (manufacturer principal))
    (default-to false (get authorized (map-get? authorized-manufacturers { manufacturer: manufacturer })))
)

;; Get total warranties count
(define-read-only (get-warranty-count)
    (var-get warranty-counter)
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
    (var-get contract-paused)
)


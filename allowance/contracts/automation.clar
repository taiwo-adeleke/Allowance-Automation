;; Allowance Automation Smart Contract
;; Automates periodic allowance distributions with advanced features

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-invalid-frequency (err u104))
(define-constant err-already-exists (err u105))
(define-constant err-not-active (err u106))
(define-constant err-too-early (err u107))
(define-constant err-invalid-recipient (err u108))
(define-constant err-paused (err u109))

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-allowances-distributed uint u0)
(define-data-var total-recipients uint u0)

;; Data Maps
(define-map allowances
    { recipient: principal }
    {
        amount: uint,
        frequency: uint,
        last-claim: uint,
        next-claim: uint,
        total-claimed: uint,
        active: bool,
        sponsor: principal
    }
)

(define-map sponsors
    { sponsor: principal }
    {
        total-sponsored: uint,
        active-recipients: uint,
        total-distributed: uint
    }
)

(define-map recipient-history
    { recipient: principal, index: uint }
    {
        amount: uint,
        timestamp: uint,
        block-height: uint
    }
)

(define-map claim-counts
    { recipient: principal }
    { count: uint }
)

;; Read-only functions
(define-read-only (get-allowance (recipient principal))
    (map-get? allowances { recipient: recipient })
)

(define-read-only (get-sponsor-info (sponsor principal))
    (map-get? sponsors { sponsor: sponsor })
)

(define-read-only (get-claim-history (recipient principal) (index uint))
    (map-get? recipient-history { recipient: recipient, index: index })
)

(define-read-only (get-claim-count (recipient principal))
    (default-to { count: u0 } (map-get? claim-counts { recipient: recipient }))
)

(define-read-only (is-claim-available (recipient principal))
    (match (map-get? allowances { recipient: recipient })
        allowance-data
        (ok (and 
            (get active allowance-data)
            (>= block-height (get next-claim allowance-data))
            (not (var-get contract-paused))
        ))
        (ok false)
    )
)

(define-read-only (get-contract-stats)
    (ok {
        total-distributed: (var-get total-allowances-distributed),
        total-recipients: (var-get total-recipients),
        is-paused: (var-get contract-paused)
    })
)

(define-read-only (calculate-next-claim (current-block uint) (frequency uint))
    (ok (+ current-block frequency))
)

(define-read-only (get-time-until-claim (recipient principal))
    (match (map-get? allowances { recipient: recipient })
        allowance-data
        (if (>= block-height (get next-claim allowance-data))
            (ok u0)
            (ok (- (get next-claim allowance-data) block-height))
        )
        err-not-found
    )
)

;; Private functions
(define-private (record-claim-history (recipient principal) (amount uint))
    (let
        (
            (current-count (get count (get-claim-count recipient)))
        )
        (map-set recipient-history
            { recipient: recipient, index: current-count }
            {
                amount: amount,
                timestamp: burn-block-height,
                block-height: block-height
            }
        )
        (map-set claim-counts
            { recipient: recipient }
            { count: (+ current-count u1) }
        )
    )
)

(define-private (update-sponsor-stats (sponsor principal) (amount uint))
    (match (map-get? sponsors { sponsor: sponsor })
        sponsor-data
        (map-set sponsors
            { sponsor: sponsor }
            {
                total-sponsored: (get total-sponsored sponsor-data),
                active-recipients: (get active-recipients sponsor-data),
                total-distributed: (+ (get total-distributed sponsor-data) amount)
            }
        )
        true
    )
)

;; Public functions
(define-public (setup-allowance (recipient principal) (amount uint) (frequency uint))
    (begin
        (asserts! (not (var-get contract-paused)) err-paused)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (> frequency u0) err-invalid-frequency)
        (asserts! (not (is-eq recipient tx-sender)) err-invalid-recipient)
        (asserts! (is-none (map-get? allowances { recipient: recipient })) err-already-exists)
        
        (map-set allowances
            { recipient: recipient }
            {
                amount: amount,
                frequency: frequency,
                last-claim: block-height,
                next-claim: (+ block-height frequency),
                total-claimed: u0,
                active: true,
                sponsor: tx-sender
            }
        )
        
        (match (map-get? sponsors { sponsor: tx-sender })
            sponsor-data
            (map-set sponsors
                { sponsor: tx-sender }
                {
                    total-sponsored: (+ (get total-sponsored sponsor-data) amount),
                    active-recipients: (+ (get active-recipients sponsor-data) u1),
                    total-distributed: (get total-distributed sponsor-data)
                }
            )
            (map-set sponsors
                { sponsor: tx-sender }
                {
                    total-sponsored: amount,
                    active-recipients: u1,
                    total-distributed: u0
                }
            )
        )
        
        (var-set total-recipients (+ (var-get total-recipients) u1))
        (ok true)
    )
)

(define-public (claim-allowance)
    (let
        (
            (recipient tx-sender)
            (allowance-data (unwrap! (map-get? allowances { recipient: recipient }) err-not-found))
        )
        (asserts! (not (var-get contract-paused)) err-paused)
        (asserts! (get active allowance-data) err-not-active)
        (asserts! (>= block-height (get next-claim allowance-data)) err-too-early)
        
        (try! (stx-transfer? (get amount allowance-data) (get sponsor allowance-data) recipient))
        
        (map-set allowances
            { recipient: recipient }
            (merge allowance-data {
                last-claim: block-height,
                next-claim: (+ block-height (get frequency allowance-data)),
                total-claimed: (+ (get total-claimed allowance-data) (get amount allowance-data))
            })
        )
        
        (record-claim-history recipient (get amount allowance-data))
        (update-sponsor-stats (get sponsor allowance-data) (get amount allowance-data))
        (var-set total-allowances-distributed (+ (var-get total-allowances-distributed) (get amount allowance-data)))
        
        (ok (get amount allowance-data))
    )
)

(define-public (update-allowance-amount (recipient principal) (new-amount uint))
    (let
        (
            (allowance-data (unwrap! (map-get? allowances { recipient: recipient }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get sponsor allowance-data)) err-owner-only)
        (asserts! (> new-amount u0) err-invalid-amount)
        
        (ok (map-set allowances
            { recipient: recipient }
            (merge allowance-data { amount: new-amount })
        ))
    )
)

(define-public (update-allowance-frequency (recipient principal) (new-frequency uint))
    (let
        (
            (allowance-data (unwrap! (map-get? allowances { recipient: recipient }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get sponsor allowance-data)) err-owner-only)
        (asserts! (> new-frequency u0) err-invalid-frequency)
        
        (ok (map-set allowances
            { recipient: recipient }
            (merge allowance-data { frequency: new-frequency })
        ))
    )
)

(define-public (toggle-allowance-status (recipient principal))
    (let
        (
            (allowance-data (unwrap! (map-get? allowances { recipient: recipient }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get sponsor allowance-data)) err-owner-only)
        
        (ok (map-set allowances
            { recipient: recipient }
            (merge allowance-data { active: (not (get active allowance-data)) })
        ))
    )
)

(define-public (remove-allowance (recipient principal))
    (let
        (
            (allowance-data (unwrap! (map-get? allowances { recipient: recipient }) err-not-found))
            (sponsor (get sponsor allowance-data))
            (sponsor-data (unwrap! (map-get? sponsors { sponsor: sponsor }) err-not-found))
        )
        (asserts! (is-eq tx-sender sponsor) err-owner-only)
        
        (map-delete allowances { recipient: recipient })
        
        (map-set sponsors
            { sponsor: sponsor }
            {
                total-sponsored: (get total-sponsored sponsor-data),
                active-recipients: (if (> (get active-recipients sponsor-data) u0)
                    (- (get active-recipients sponsor-data) u1)
                    u0
                ),
                total-distributed: (get total-distributed sponsor-data)
            }
        )
        
        (ok true)
    )
)

(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused true)
        (ok true)
    )
)

(define-public (resume-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused false)
        (ok true)
    )
)

(define-public (emergency-withdraw (amount uint) (recipient principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (try! (stx-transfer? amount tx-sender recipient))
        (ok true)
    )
)
;; Data Contributor Rewards Contract
;; Manages reward distribution for weather data contributors

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u200))
(define-constant ERR_INSUFFICIENT_BALANCE (err u201))
(define-constant ERR_INVALID_AMOUNT (err u202))
(define-constant ERR_CONTRIBUTOR_NOT_FOUND (err u203))
(define-constant ERR_ALREADY_CLAIMED (err u204))
(define-constant ERR_INVALID_QUALITY_SCORE (err u205))
(define-constant ERR_REWARD_POOL_EMPTY (err u206))
(define-constant ERR_MINIMUM_NOT_MET (err u207))
(define-constant ERR_DISTRIBUTION_FAILED (err u208))

;; Token constants
(define-constant TOKEN_DECIMALS u6)
(define-constant BASE_REWARD u1000000) ;; 1 token base reward
(define-constant QUALITY_MULTIPLIER u10000) ;; 0.01 multiplier per quality point
(define-constant GEOGRAPHIC_BONUS u500000) ;; 0.5 token bonus for unique locations
(define-constant CONSISTENCY_BONUS u200000) ;; 0.2 token bonus for consistent contributors

;; Data structures
(define-map contributor-profiles
  { contributor: principal }
  {
    total-contributions: uint,
    total-rewards-earned: uint,
    average-quality-score: uint,
    reputation-score: uint,
    last-activity: uint,
    geographic-coverage: uint,
    consistency-streak: uint,
    active-status: bool
  }
)

(define-map reward-distributions
  { distribution-id: uint }
  {
    contributor: principal,
    amount: uint,
    quality-score: uint,
    data-usage-count: uint,
    geographic-bonus: uint,
    consistency-bonus: uint,
    timestamp: uint,
    claimed: bool
  }
)

(define-map usage-tracking
  { data-hash: (buff 32) }
  {
    contributor: principal,
    usage-count: uint,
    revenue-generated: uint,
    last-accessed: uint,
    quality-rating: uint
  }
)

(define-map reputation-scores
  { contributor: principal, period: uint }
  {
    accuracy-score: uint,
    reliability-score: uint,
    volume-score: uint,
    geographic-score: uint,
    final-reputation: uint
  }
)

(define-map penalty-system
  { contributor: principal }
  {
    total-penalties: uint,
    last-penalty: uint,
    penalty-reason: (string-ascii 64),
    rehabilitation-deadline: uint,
    penalty-active: bool
  }
)

;; Data variables
(define-data-var contract-admin principal CONTRACT_OWNER)
(define-data-var reward-pool-balance uint u100000000000) ;; 100,000 tokens
(define-data-var total-rewards-distributed uint u0)
(define-data-var minimum-quality-threshold uint u75)
(define-data-var minimum-contribution-count uint u10)
(define-data-var next-distribution-id uint u1)
(define-data-var distribution-period uint u144) ;; ~24 hours in blocks
(define-data-var last-distribution-time uint u0)

;; Authorization functions
(define-private (is-authorized (user principal))
  (or 
    (is-eq user (var-get contract-admin))
    (is-eq user CONTRACT_OWNER)
  )
)

;; Helper functions
(define-private (min (a uint) (b uint))
  (if (<= a b) a b)
)

(define-private (max (a uint) (b uint))
  (if (>= a b) a b)
)

;; Contributor management
(define-public (register-contributor)
  (begin
    (asserts! (is-none (map-get? contributor-profiles { contributor: tx-sender })) ERR_NOT_AUTHORIZED)
    
    (map-set contributor-profiles
      { contributor: tx-sender }
      {
        total-contributions: u0,
        total-rewards-earned: u0,
        average-quality-score: u0,
        reputation-score: u100,
        last-activity: block-height,
        geographic-coverage: u0,
        consistency-streak: u0,
        active-status: true
      }
    )
    (ok tx-sender)
  )
)

;; Update contributor metrics after data submission
(define-public (update-contributor-metrics
    (contributor principal)
    (quality-score uint)
    (geographic-uniqueness uint)
  )
  (let
    (
      (profile (unwrap! (map-get? contributor-profiles { contributor: contributor }) ERR_CONTRIBUTOR_NOT_FOUND))
      (new-total-contributions (+ (get total-contributions profile) u1))
      (new-avg-quality (/ (+ (* (get average-quality-score profile) (get total-contributions profile)) quality-score) new-total-contributions))
      (new-streak (if (< (- block-height (get last-activity profile)) u50) (+ (get consistency-streak profile) u1) u0))
    )
    (asserts! (and (>= quality-score u1) (<= quality-score u100)) ERR_INVALID_QUALITY_SCORE)
    
    (map-set contributor-profiles
      { contributor: contributor }
      {
        total-contributions: new-total-contributions,
        total-rewards-earned: (get total-rewards-earned profile),
        average-quality-score: new-avg-quality,
        reputation-score: (calculate-reputation-score new-avg-quality new-streak geographic-uniqueness),
        last-activity: block-height,
        geographic-coverage: (+ (get geographic-coverage profile) geographic-uniqueness),
        consistency-streak: new-streak,
        active-status: true
      }
    )
    (ok new-total-contributions)
  )
)

;; Calculate reputation score based on multiple factors
(define-private (calculate-reputation-score (avg-quality uint) (streak uint) (geographic uint))
  (let
    (
      (quality-component (/ (* avg-quality u40) u100))
      (streak-component (min (/ (* streak u30) u100) u30))
      (geographic-component (min (/ (* geographic u30) u10) u30))
    )
    (min (+ quality-component streak-component geographic-component) u100)
  )
)

;; Track data usage for revenue sharing
(define-public (track-data-usage
    (data-hash (buff 32))
    (contributor principal)
    (revenue-amount uint)
    (quality-rating uint)
  )
  (let
    (
      (existing-usage (default-to 
        { contributor: contributor, usage-count: u0, revenue-generated: u0, last-accessed: u0, quality-rating: u0 }
        (map-get? usage-tracking { data-hash: data-hash })
      ))
    )
    (asserts! (> revenue-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (and (>= quality-rating u1) (<= quality-rating u100)) ERR_INVALID_QUALITY_SCORE)
    
    (map-set usage-tracking
      { data-hash: data-hash }
      {
        contributor: contributor,
        usage-count: (+ (get usage-count existing-usage) u1),
        revenue-generated: (+ (get revenue-generated existing-usage) revenue-amount),
        last-accessed: block-height,
        quality-rating: quality-rating
      }
    )
    (ok (+ (get usage-count existing-usage) u1))
  )
)

;; Calculate reward amount based on multiple factors
(define-private (calculate-reward-amount
    (quality-score uint)
    (usage-count uint)
    (geographic-bonus uint)
    (consistency-streak uint)
  )
  (let
    (
      (base-amount BASE_REWARD)
      (quality-bonus (/ (* quality-score QUALITY_MULTIPLIER) u100))
      (usage-bonus (/ (* usage-count u100000) u10)) ;; 0.01 token per usage
      (geo-bonus (if (> geographic-bonus u0) GEOGRAPHIC_BONUS u0))
      (streak-bonus (if (>= consistency-streak u7) CONSISTENCY_BONUS u0))
    )
    (+ base-amount quality-bonus usage-bonus geo-bonus streak-bonus)
  )
)

;; Create reward distribution
(define-public (create-reward-distribution
    (contributor principal)
    (quality-score uint)
    (usage-count uint)
    (geographic-bonus uint)
  )
  (let
    (
      (profile (unwrap! (map-get? contributor-profiles { contributor: contributor }) ERR_CONTRIBUTOR_NOT_FOUND))
      (distribution-id (var-get next-distribution-id))
      (reward-amount (calculate-reward-amount quality-score usage-count geographic-bonus (get consistency-streak profile)))
    )
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (>= (var-get reward-pool-balance) reward-amount) ERR_REWARD_POOL_EMPTY)
    (asserts! (>= quality-score (var-get minimum-quality-threshold)) ERR_MINIMUM_NOT_MET)
    (asserts! (>= (get total-contributions profile) (var-get minimum-contribution-count)) ERR_MINIMUM_NOT_MET)
    
    (map-set reward-distributions
      { distribution-id: distribution-id }
      {
        contributor: contributor,
        amount: reward-amount,
        quality-score: quality-score,
        data-usage-count: usage-count,
        geographic-bonus: geographic-bonus,
        consistency-bonus: (if (>= (get consistency-streak profile) u7) CONSISTENCY_BONUS u0),
        timestamp: block-height,
        claimed: false
      }
    )
    
    (var-set next-distribution-id (+ distribution-id u1))
    (ok distribution-id)
  )
)

;; Claim reward distribution
(define-public (claim-reward (distribution-id uint))
  (let
    (
      (distribution (unwrap! (map-get? reward-distributions { distribution-id: distribution-id }) ERR_CONTRIBUTOR_NOT_FOUND))
      (profile (unwrap! (map-get? contributor-profiles { contributor: tx-sender }) ERR_CONTRIBUTOR_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get contributor distribution)) ERR_NOT_AUTHORIZED)
    (asserts! (not (get claimed distribution)) ERR_ALREADY_CLAIMED)
    (asserts! (>= (var-get reward-pool-balance) (get amount distribution)) ERR_INSUFFICIENT_BALANCE)
    
    ;; Update distribution status
    (map-set reward-distributions
      { distribution-id: distribution-id }
      (merge distribution { claimed: true })
    )
    
    ;; Update pool balance and contributor profile
    (var-set reward-pool-balance (- (var-get reward-pool-balance) (get amount distribution)))
    (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) (get amount distribution)))
    
    (map-set contributor-profiles
      { contributor: tx-sender }
      (merge profile { total-rewards-earned: (+ (get total-rewards-earned profile) (get amount distribution)) })
    )
    
    (ok (get amount distribution))
  )
)

;; Batch reward distribution for multiple contributors
(define-public (batch-distribute-rewards
    (distributions (list 20 { contributor: principal, quality-score: uint, usage-count: uint, geographic-bonus: uint }))
  )
  (begin
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (fold process-batch-distribution distributions (ok u0))
  )
)

;; Helper function for batch processing
(define-private (process-batch-distribution
    (distribution-data { contributor: principal, quality-score: uint, usage-count: uint, geographic-bonus: uint })
    (previous-result (response uint uint))
  )
  (match previous-result
    ok-value
      (match (create-reward-distribution 
        (get contributor distribution-data)
        (get quality-score distribution-data)
        (get usage-count distribution-data)
        (get geographic-bonus distribution-data)
      )
        success (ok (+ ok-value u1))
        error previous-result
      )
    error-value previous-result
  )
)

;; Penalty system for poor quality data
(define-public (apply-penalty
    (contributor principal)
    (penalty-amount uint)
    (reason (string-ascii 64))
  )
  (let
    (
      (profile (unwrap! (map-get? contributor-profiles { contributor: contributor }) ERR_CONTRIBUTOR_NOT_FOUND))
      (existing-penalty (default-to 
        { total-penalties: u0, last-penalty: u0, penalty-reason: "", rehabilitation-deadline: u0, penalty-active: false }
        (map-get? penalty-system { contributor: contributor })
      ))
    )
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (> penalty-amount u0) ERR_INVALID_AMOUNT)
    
    (map-set penalty-system
      { contributor: contributor }
      {
        total-penalties: (+ (get total-penalties existing-penalty) penalty-amount),
        last-penalty: block-height,
        penalty-reason: reason,
        rehabilitation-deadline: (+ block-height u1000), ;; ~7 days
        penalty-active: true
      }
    )
    
    ;; Reduce reputation score
    (map-set contributor-profiles
      { contributor: contributor }
      (merge profile { reputation-score: (max (- (get reputation-score profile) u20) u0) })
    )
    
    (ok penalty-amount)
  )
)

;; Read-only functions
(define-read-only (get-contributor-profile (contributor principal))
  (map-get? contributor-profiles { contributor: contributor })
)

(define-read-only (get-reward-distribution (distribution-id uint))
  (map-get? reward-distributions { distribution-id: distribution-id })
)

(define-read-only (get-usage-tracking (data-hash (buff 32)))
  (map-get? usage-tracking { data-hash: data-hash })
)

(define-read-only (get-reputation-score (contributor principal) (period uint))
  (map-get? reputation-scores { contributor: contributor, period: period })
)

(define-read-only (get-penalty-status (contributor principal))
  (map-get? penalty-system { contributor: contributor })
)

(define-read-only (get-reward-pool-status)
  {
    current-balance: (var-get reward-pool-balance),
    total-distributed: (var-get total-rewards-distributed),
    minimum-quality: (var-get minimum-quality-threshold),
    minimum-contributions: (var-get minimum-contribution-count),
    next-distribution-id: (var-get next-distribution-id)
  }
)

(define-read-only (calculate-potential-reward
    (contributor principal)
    (quality-score uint)
    (usage-count uint)
    (geographic-bonus uint)
  )
  (match (map-get? contributor-profiles { contributor: contributor })
    profile (ok (calculate-reward-amount quality-score usage-count geographic-bonus (get consistency-streak profile)))
    ERR_CONTRIBUTOR_NOT_FOUND
  )
)

;; Admin functions
(define-public (add-to-reward-pool (amount uint))
  (begin
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (var-set reward-pool-balance (+ (var-get reward-pool-balance) amount))
    (ok (var-get reward-pool-balance))
  )
)

(define-public (set-minimum-quality-threshold (new-threshold uint))
  (begin
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (and (>= new-threshold u1) (<= new-threshold u100)) ERR_INVALID_AMOUNT)
    (var-set minimum-quality-threshold new-threshold)
    (ok new-threshold)
  )
)

(define-public (set-minimum-contribution-count (new-count uint))
  (begin
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (> new-count u0) ERR_INVALID_AMOUNT)
    (var-set minimum-contribution-count new-count)
    (ok new-count)
  )
)

(define-public (emergency-pause-rewards)
  (begin
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (var-set reward-pool-balance u0)
    (ok true)
  )
)


;; title: data-contributor-rewards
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


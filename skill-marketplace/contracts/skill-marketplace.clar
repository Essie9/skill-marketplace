;; Skill Marketplace - Decentralized Freelance Platform with Escrow
;; A production-ready smart contract for trustless service trading

;; Constants
(define-constant contract-owner tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-PARAMS (err u103))
(define-constant ERR-INSUFFICIENT-PAYMENT (err u104))
(define-constant ERR-INVALID-STATUS (err u105))
(define-constant ERR-PAUSED (err u106))
(define-constant ERR-DEADLINE-PASSED (err u107))
(define-constant ERR-TOO-EARLY (err u108))
(define-constant ERR-ALREADY-REVIEWED (err u109))
(define-constant ERR-DISPUTE-ACTIVE (err u110))

;; Order Status Constants
(define-constant STATUS-CREATED u1)
(define-constant STATUS-ACCEPTED u2)
(define-constant STATUS-IN-PROGRESS u3)
(define-constant STATUS-DELIVERED u4)
(define-constant STATUS-COMPLETED u5)
(define-constant STATUS-DISPUTED u6)
(define-constant STATUS-CANCELLED u7)
(define-constant STATUS-REFUNDED u8)

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var service-nonce uint u0)
(define-data-var order-nonce uint u0)
(define-data-var dispute-nonce uint u0)
(define-data-var platform-fee-basis-points uint u500) ;; 5%
(define-data-var minimum-order-amount uint u1000000) ;; 1 STX
(define-data-var dispute-stake-percentage uint u10) ;; 10% of order value
(define-data-var auto-release-delay uint u2016) ;; ~14 days
(define-data-var dispute-window uint u1008) ;; ~7 days
(define-data-var accumulated-fees uint u0)

;; Data Maps

;; Services
(define-map services
  uint
  {
    provider: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    category: (string-ascii 50),
    price: uint,
    delivery-time: uint,
    is-active: bool,
    total-orders: uint,
    completed-orders: uint,
    created-at: uint
  }
)

;; Orders
(define-map orders
  uint
  {
    service-id: uint,
    client: principal,
    provider: principal,
    amount: uint,
    status: uint,
    requirements: (string-ascii 500),
    delivery-hash: (optional (buff 32)),
    created-at: uint,
    deadline: uint,
    delivered-at: (optional uint),
    completed-at: (optional uint),
    client-reviewed: bool,
    provider-reviewed: bool
  }
)

;; Escrow Balances
(define-map escrow-balances uint uint)

;; Provider Statistics
(define-map provider-stats
  principal
  {
    total-services: uint,
    total-orders: uint,
    completed-orders: uint,
    total-earned: uint,
    average-rating: uint,
    rating-count: uint,
    response-time-avg: uint,
    active-orders: uint
  }
)

;; Client Statistics
(define-map client-stats
  principal
  {
    total-orders: uint,
    completed-orders: uint,
    total-spent: uint,
    average-rating: uint,
    rating-count: uint
  }
)

;; Reviews
(define-map reviews
  { order-id: uint, reviewer: principal }
  {
    rating: uint,
    comment: (string-ascii 500),
    created-at: uint
  }
)

;; Disputes
(define-map disputes
  uint
  {
    order-id: uint,
    initiator: principal,
    reason: (string-ascii 500),
    evidence-hash: (optional (buff 32)),
    stake-amount: uint,
    created-at: uint,
    resolved: bool,
    resolution: (optional (string-ascii 200)),
    winner: (optional principal),
    arbitrator: (optional principal)
  }
)

;; Arbitrators
(define-map arbitrators principal bool)

;; Service Categories
(define-map categories (string-ascii 50) bool)

;; Earnings Withdrawable
(define-map withdrawable-earnings principal uint)

;; Private Functions

(define-private (is-paused)
  (var-get contract-paused)
)

(define-private (check-not-paused)
  (if (is-paused)
    ERR-PAUSED
    (ok true)
  )
)

(define-private (is-arbitrator (account principal))
  (default-to false (map-get? arbitrators account))
)

(define-private (increment-service-nonce)
  (let ((current (var-get service-nonce)))
    (var-set service-nonce (+ current u1))
    current
  )
)

(define-private (increment-order-nonce)
  (let ((current (var-get order-nonce)))
    (var-set order-nonce (+ current u1))
    current
  )
)

(define-private (increment-dispute-nonce)
  (let ((current (var-get dispute-nonce)))
    (var-set dispute-nonce (+ current u1))
    current
  )
)

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-basis-points)) u10000)
)

(define-private (calculate-dispute-stake (amount uint))
  (/ (* amount (var-get dispute-stake-percentage)) u100)
)

(define-private (update-provider-stats-order (provider principal))
  (let
    (
      (stats (default-to 
        { total-services: u0, total-orders: u0, completed-orders: u0, total-earned: u0, 
          average-rating: u0, rating-count: u0, response-time-avg: u0, active-orders: u0 }
        (map-get? provider-stats provider)
      ))
    )
    (map-set provider-stats provider (merge stats {
      total-orders: (+ (get total-orders stats) u1),
      active-orders: (+ (get active-orders stats) u1)
    }))
  )
)

(define-private (update-provider-stats-completion (provider principal) (amount uint))
  (let
    (
      (stats (unwrap-panic (map-get? provider-stats provider)))
      (platform-fee (calculate-platform-fee amount))
      (provider-earnings (- amount platform-fee))
    )
    (map-set provider-stats provider (merge stats {
      completed-orders: (+ (get completed-orders stats) u1),
      total-earned: (+ (get total-earned stats) provider-earnings),
      active-orders: (- (get active-orders stats) u1)
    }))
  )
)

(define-private (update-client-stats-order (client principal) (amount uint))
  (let
    (
      (stats (default-to 
        { total-orders: u0, completed-orders: u0, total-spent: u0, average-rating: u0, rating-count: u0 }
        (map-get? client-stats client)
      ))
    )
    (map-set client-stats client (merge stats {
      total-orders: (+ (get total-orders stats) u1),
      total-spent: (+ (get total-spent stats) amount)
    }))
  )
)

(define-private (update-client-stats-completion (client principal))
  (let
    (
      (stats (unwrap-panic (map-get? client-stats client)))
    )
    (map-set client-stats client (merge stats {
      completed-orders: (+ (get completed-orders stats) u1)
    }))
  )
)

(define-private (add-withdrawable-earnings (provider principal) (amount uint))
  (let
    (
      (current (default-to u0 (map-get? withdrawable-earnings provider)))
    )
    (map-set withdrawable-earnings provider (+ current amount))
  )
)

;; Public Functions - Service Management

(define-public (create-service 
  (title (string-ascii 100))
  (description (string-ascii 500))
  (price uint)
  (delivery-time uint)
  (category (string-ascii 50)))
  (let
    (
      (service-id (increment-service-nonce))
    )
    (asserts! (> (len title) u0) ERR-INVALID-PARAMS)
    (asserts! (>= price (var-get minimum-order-amount)) ERR-INVALID-PARAMS)
    (asserts! (> delivery-time u0) ERR-INVALID-PARAMS)
    (try! (check-not-paused))
    
    (map-set services service-id {
      provider: tx-sender,
      title: title,
      description: description,
      category: category,
      price: price,
      delivery-time: delivery-time,
      is-active: true,
      total-orders: u0,
      completed-orders: u0,
      created-at: stacks-block-height
    })
    
    ;; Initialize category if new
    (map-set categories category true)
    
    ;; Update provider stats
    (match (map-get? provider-stats tx-sender)
      existing-stats
        (map-set provider-stats tx-sender (merge existing-stats {
          total-services: (+ (get total-services existing-stats) u1)
        }))
      (map-set provider-stats tx-sender {
        total-services: u1,
        total-orders: u0,
        completed-orders: u0,
        total-earned: u0,
        average-rating: u0,
        rating-count: u0,
        response-time-avg: u0,
        active-orders: u0
      })
    )
    
    (ok service-id)
  )
)

(define-public (update-service-price (service-id uint) (new-price uint))
  (let
    (
      (service (unwrap! (map-get? services service-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get provider service)) ERR-NOT-AUTHORIZED)
    (asserts! (>= new-price (var-get minimum-order-amount)) ERR-INVALID-PARAMS)
    (try! (check-not-paused))
    
    (map-set services service-id (merge service { price: new-price }))
    (ok true)
  )
)

(define-public (toggle-service-availability (service-id uint))
  (let
    (
      (service (unwrap! (map-get? services service-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get provider service)) ERR-NOT-AUTHORIZED)
    (try! (check-not-paused))
    
    (map-set services service-id (merge service { is-active: (not (get is-active service)) }))
    (ok true)
  )
)

;; Public Functions - Order Management

(define-public (hire-service (service-id uint) (requirements (string-ascii 500)))
  (let
    (
      (service (unwrap! (map-get? services service-id) ERR-NOT-FOUND))
      (order-id (increment-order-nonce))
      (amount (get price service))
      (deadline (+ stacks-block-height (get delivery-time service)))
    )
    (asserts! (get is-active service) ERR-INVALID-STATUS)
    (asserts! (not (is-eq tx-sender (get provider service))) ERR-INVALID-PARAMS)
    (asserts! (> (len requirements) u0) ERR-INVALID-PARAMS)
    (try! (check-not-paused))
    
    ;; Transfer payment to escrow
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Create order
    (map-set orders order-id {
      service-id: service-id,
      client: tx-sender,
      provider: (get provider service),
      amount: amount,
      status: STATUS-ACCEPTED,
      requirements: requirements,
      delivery-hash: none,
      created-at: stacks-block-height,
      deadline: deadline,
      delivered-at: none,
      completed-at: none,
      client-reviewed: false,
      provider-reviewed: false
    })
    
    ;; Store in escrow
    (map-set escrow-balances order-id amount)
    
    ;; Update service stats
    (map-set services service-id (merge service {
      total-orders: (+ (get total-orders service) u1)
    }))
    
    ;; Update user stats
    (update-provider-stats-order (get provider service))
    (update-client-stats-order tx-sender amount)
    
    (ok order-id)
  )
)

(define-public (deliver-work (order-id uint) (delivery-hash (buff 32)))
  (let
    (
      (order (unwrap! (map-get? orders order-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get provider order)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-ACCEPTED) ERR-INVALID-STATUS)
    (asserts! (<= stacks-block-height (get deadline order)) ERR-DEADLINE-PASSED)
    (try! (check-not-paused))
    
    (map-set orders order-id (merge order {
      status: STATUS-DELIVERED,
      delivery-hash: (some delivery-hash),
      delivered-at: (some stacks-block-height)
    }))
    
    (ok true)
  )
)

(define-public (approve-delivery (order-id uint))
  (let
    (
      (order (unwrap! (map-get? orders order-id) ERR-NOT-FOUND))
      (escrow-amount (unwrap! (map-get? escrow-balances order-id) ERR-NOT-FOUND))
      (platform-fee (calculate-platform-fee escrow-amount))
      (provider-payment (- escrow-amount platform-fee))
    )
    (asserts! (is-eq tx-sender (get client order)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-DELIVERED) ERR-INVALID-STATUS)
    (try! (check-not-paused))
    
    ;; Release payment to provider
    (try! (as-contract (stx-transfer? provider-payment tx-sender (get provider order))))
    
    ;; Collect platform fee
    (var-set accumulated-fees (+ (var-get accumulated-fees) platform-fee))
    
    ;; Update order status
    (map-set orders order-id (merge order {
      status: STATUS-COMPLETED,
      completed-at: (some stacks-block-height)
    }))
    
    ;; Clear escrow
    (map-delete escrow-balances order-id)
    
    ;; Update stats
    (update-provider-stats-completion (get provider order) escrow-amount)
    (update-client-stats-completion (get client order))
    
    ;; Update service completion count
    (let ((service (unwrap-panic (map-get? services (get service-id order)))))
      (map-set services (get service-id order) 
        (merge service { completed-orders: (+ (get completed-orders service) u1) }))
    )
    
    (ok true)
  )
)

(define-public (request-revision (order-id uint) (revision-notes (string-ascii 500)))
  (let
    (
      (order (unwrap! (map-get? orders order-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get client order)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-DELIVERED) ERR-INVALID-STATUS)
    (try! (check-not-paused))
    
    (map-set orders order-id (merge order { status: STATUS-ACCEPTED }))
    (ok true)
  )
)

(define-public (cancel-order (order-id uint))
  (let
    (
      (order (unwrap! (map-get? orders order-id) ERR-NOT-FOUND))
      (escrow-amount (unwrap! (map-get? escrow-balances order-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get client order)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-ACCEPTED) ERR-INVALID-STATUS)
    (try! (check-not-paused))
    
    ;; Refund client
    (try! (as-contract (stx-transfer? escrow-amount tx-sender (get client order))))
    
    ;; Update order
    (map-set orders order-id (merge order { status: STATUS-CANCELLED }))
    
    ;; Clear escrow
    (map-delete escrow-balances order-id)
    
    ;; Update provider active orders
    (let ((stats (unwrap-panic (map-get? provider-stats (get provider order)))))
      (map-set provider-stats (get provider order)
        (merge stats { active-orders: (- (get active-orders stats) u1) }))
    )
    
    (ok true)
  )
)

(define-public (auto-release-payment (order-id uint))
  (let
    (
      (order (unwrap! (map-get? orders order-id) ERR-NOT-FOUND))
      (escrow-amount (unwrap! (map-get? escrow-balances order-id) ERR-NOT-FOUND))
      (platform-fee (calculate-platform-fee escrow-amount))
      (provider-payment (- escrow-amount platform-fee))
      (delivered-at (unwrap! (get delivered-at order) ERR-INVALID-STATUS))
      (release-block (+ delivered-at (var-get auto-release-delay)))
    )
    (asserts! (is-eq (get status order) STATUS-DELIVERED) ERR-INVALID-STATUS)
    (asserts! (>= stacks-block-height release-block) ERR-TOO-EARLY)
    (try! (check-not-paused))
    
    ;; Release payment to provider
    (try! (as-contract (stx-transfer? provider-payment tx-sender (get provider order))))
    
    ;; Collect platform fee
    (var-set accumulated-fees (+ (var-get accumulated-fees) platform-fee))
    
    ;; Update order
    (map-set orders order-id (merge order {
      status: STATUS-COMPLETED,
      completed-at: (some stacks-block-height)
    }))
    
    ;; Clear escrow
    (map-delete escrow-balances order-id)
    
    ;; Update stats
    (update-provider-stats-completion (get provider order) escrow-amount)
    (update-client-stats-completion (get client order))
    
    (ok true)
  )
)

;; Public Functions - Reviews

(define-public (submit-review (order-id uint) (rating uint) (comment (string-ascii 500)))
  (let
    (
      (order (unwrap! (map-get? orders order-id) ERR-NOT-FOUND))
      (is-client (is-eq tx-sender (get client order)))
      (is-provider (is-eq tx-sender (get provider order)))
    )
    (asserts! (or is-client is-provider) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-COMPLETED) ERR-INVALID-STATUS)
    (asserts! (and (>= rating u1) (<= rating u5)) ERR-INVALID-PARAMS)
    (try! (check-not-paused))
    
    ;; Check if already reviewed
    (asserts! 
      (if is-client 
        (not (get client-reviewed order))
        (not (get provider-reviewed order)))
      ERR-ALREADY-REVIEWED
    )
    
    ;; Store review
    (map-set reviews { order-id: order-id, reviewer: tx-sender }
      {
        rating: rating,
        comment: comment,
        created-at: stacks-block-height
      }
    )
    
    ;; Update order review status
    (map-set orders order-id 
      (if is-client
        (merge order { client-reviewed: true })
        (merge order { provider-reviewed: true })
      )
    )
    
    ;; Update ratings
    (if is-client
      ;; Client reviewing provider
      (let
        (
          (stats (unwrap-panic (map-get? provider-stats (get provider order))))
          (new-count (+ (get rating-count stats) u1))
          (new-total (+ (* (get average-rating stats) (get rating-count stats)) rating))
          (new-avg (/ new-total new-count))
        )
        (map-set provider-stats (get provider order)
          (merge stats {
            average-rating: new-avg,
            rating-count: new-count
          })
        )
      )
      ;; Provider reviewing client
      (let
        (
          (stats (unwrap-panic (map-get? client-stats (get client order))))
          (new-count (+ (get rating-count stats) u1))
          (new-total (+ (* (get average-rating stats) (get rating-count stats)) rating))
          (new-avg (/ new-total new-count))
        )
        (map-set client-stats (get client order)
          (merge stats {
            average-rating: new-avg,
            rating-count: new-count
          })
        )
      )
    )
    
    (ok true)
  )
)

;; Public Functions - Disputes

(define-public (initiate-dispute (order-id uint) (reason (string-ascii 500)) (evidence-hash (buff 32)))
  (let
    (
      (order (unwrap! (map-get? orders order-id) ERR-NOT-FOUND))
      (dispute-id (increment-dispute-nonce))
      (stake-amount (calculate-dispute-stake (get amount order)))
      (delivered-at (unwrap! (get delivered-at order) ERR-INVALID-STATUS))
      (dispute-deadline (+ delivered-at (var-get dispute-window)))
    )
    (asserts! (is-eq tx-sender (get client order)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-DELIVERED) ERR-INVALID-STATUS)
    (asserts! (<= stacks-block-height dispute-deadline) ERR-DEADLINE-PASSED)
    (try! (check-not-paused))
    
    ;; Stake for dispute
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Create dispute
    (map-set disputes dispute-id {
      order-id: order-id,
      initiator: tx-sender,
      reason: reason,
      evidence-hash: (some evidence-hash),
      stake-amount: stake-amount,
      created-at: stacks-block-height,
      resolved: false,
      resolution: none,
      winner: none,
      arbitrator: none
    })
    
    ;; Update order status
    (map-set orders order-id (merge order { status: STATUS-DISPUTED }))
    
    (ok dispute-id)
  )
)

(define-public (resolve-dispute (dispute-id uint) (client-wins bool) (resolution (string-ascii 200)))
  (let
    (
      (dispute (unwrap! (map-get? disputes dispute-id) ERR-NOT-FOUND))
      (order (unwrap! (map-get? orders (get order-id dispute)) ERR-NOT-FOUND))
      (escrow-amount (unwrap! (map-get? escrow-balances (get order-id dispute)) ERR-NOT-FOUND))
    )
    (asserts! (is-arbitrator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (get resolved dispute)) ERR-INVALID-STATUS)
    (try! (check-not-paused))
    
    (if client-wins
      (begin
        ;; Refund client
        (try! (as-contract (stx-transfer? escrow-amount tx-sender (get client order))))
        ;; Reward arbitrator from provider's dispute stake
        (try! (as-contract (stx-transfer? (/ (get stake-amount dispute) u2) tx-sender tx-sender)))
        ;; Return client's dispute stake
        (try! (as-contract (stx-transfer? (get stake-amount dispute) tx-sender (get initiator dispute))))
      )
      (begin
        ;; Pay provider
        (let
          (
            (platform-fee (calculate-platform-fee escrow-amount))
            (provider-payment (- escrow-amount platform-fee))
          )
          (try! (as-contract (stx-transfer? provider-payment tx-sender (get provider order))))
          (var-set accumulated-fees (+ (var-get accumulated-fees) platform-fee))
        )
        ;; Slash client's dispute stake (half to arbitrator, half to provider)
        (try! (as-contract (stx-transfer? (/ (get stake-amount dispute) u2) tx-sender tx-sender)))
        (try! (as-contract (stx-transfer? (/ (get stake-amount dispute) u2) tx-sender (get provider order))))
      )
    )
    
    ;; Update dispute
    (map-set disputes dispute-id (merge dispute {
      resolved: true,
      resolution: (some resolution),
      winner: (some (if client-wins (get client order) (get provider order))),
      arbitrator: (some tx-sender)
    }))
    
    ;; Update order
    (map-set orders (get order-id dispute) (merge order {
      status: (if client-wins STATUS-REFUNDED STATUS-COMPLETED),
      completed-at: (some stacks-block-height)
    }))
    
    ;; Clear escrow
    (map-delete escrow-balances (get order-id dispute))
    
    (ok true)
  )
)

;; Public Functions - Administration

(define-public (add-arbitrator (arbitrator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) ERR-NOT-AUTHORIZED)
    (map-set arbitrators arbitrator true)
    (ok true)
  )
)

(define-public (remove-arbitrator (arbitrator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) ERR-NOT-AUTHORIZED)
    (map-delete arbitrators arbitrator)
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) ERR-NOT-AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) ERR-NOT-AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

(define-public (update-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-fee u1000) ERR-INVALID-PARAMS) ;; Max 10%
    (var-set platform-fee-basis-points new-fee)
    (ok true)
  )
)

(define-public (withdraw-fees (amount uint))
  (let
    (
      (available-fees (var-get accumulated-fees))
    )
    (asserts! (is-eq tx-sender contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (<= amount available-fees) ERR-INSUFFICIENT-PAYMENT)
    
    (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
    (var-set accumulated-fees (- available-fees amount))
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-service (service-id uint))
  (ok (map-get? services service-id))
)

(define-read-only (get-order (order-id uint))
  (ok (map-get? orders order-id))
)

(define-read-only (get-provider-stats (provider principal))
  (ok (map-get? provider-stats provider))
)

(define-read-only (get-client-stats (client principal))
  (ok (map-get? client-stats client))
)

(define-read-only (get-review (order-id uint) (reviewer principal))
  (ok (map-get? reviews { order-id: order-id, reviewer: reviewer }))
)

(define-read-only (get-dispute (dispute-id uint))
  (ok (map-get? disputes dispute-id))
)

(define-read-only (is-arbitrator-active (account principal))
  (ok (is-arbitrator account))
)

(define-read-only (get-escrow-balance (order-id uint))
  (ok (map-get? escrow-balances order-id))
)

(define-read-only (get-contract-stats)
  (ok {
    paused: (is-paused),
    total-services: (var-get service-nonce),
    total-orders: (var-get order-nonce),
    total-disputes: (var-get dispute-nonce),
    platform-fee: (var-get platform-fee-basis-points),
    accumulated-fees: (var-get accumulated-fees),
    minimum-order: (var-get minimum-order-amount)
  })
)

(define-read-only (calculate-order-cost (service-id uint))
  (match (map-get? services service-id)
    service
      (let
        (
          (price (get price service))
          (fee (calculate-platform-fee price))
        )
        (ok {
          price: price,
          platform-fee: fee,
          provider-receives: (- price fee)
        })
      )
    ERR-NOT-FOUND
  )
)
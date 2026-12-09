import { useState, useEffect } from 'react';
import {
  UserProfile,
  CustomerAddress,
  Seller,
  SellerStatus,
  Product,
  Category,
  MarketplaceBanner,
  BannerTheme,
  BannerCtaAction,
  CartItem,
  Order,
  OrderItem,
  OrderStatus,
  UserRole,
  Review,
  SellerPayout,
  PayoutStatus,
  AdminAuditLog,
  CustomerSummary,
} from '../types/marketplace';
import { getSupabase, generateUuid, isUuid } from './supabaseClient';

// Compile-time fail-closed write freeze lock.
// Must remain false until hardened database security and operational verification complete.
export const MARKETPLACE_WRITES_ENABLED = false;

export function resolveEffectiveMarketplaceWritesEnabled(
  runtimeStatus: { marketplace_writes_enabled?: unknown } | null | undefined,
  runtimeError?: unknown
): boolean {
  if (!MARKETPLACE_WRITES_ENABLED || runtimeError) {
    return false;
  }
  return runtimeStatus?.marketplace_writes_enabled === true;
}

export function isMarketplaceWritesAllowed(): boolean {
  return MARKETPLACE_WRITES_ENABLED && globalState.marketplaceWritesEnabled;
}

export function assertMarketplaceWritesEnabled(): void {
  if (!isMarketplaceWritesAllowed()) {
    throw new Error('Marketplace writes are currently paused for verification.');
  }
}

// Standard fallback category taxonomy used only when the DB categories table has not been populated yet
export const INITIAL_CATEGORIES: Category[] = [
  {
    id: 'cat-mobiles',
    name: 'Mobiles & Tech',
    slug: 'mobiles',
    iconName: 'Smartphone',
    imageUrl: 'https://images.unsplash.com/photo-1511707171634-5f897ff02aa9?w=300&auto=format&fit=crop&q=80',
    itemCount: 0,
  },
  {
    id: 'cat-fashion',
    name: 'Ethnic & Fashion',
    slug: 'fashion',
    iconName: 'Shirt',
    imageUrl: 'https://images.unsplash.com/photo-1610030469983-98e550d6193c?w=300&auto=format&fit=crop&q=80',
    itemCount: 0,
  },
  {
    id: 'cat-electronics',
    name: 'Audio & Gadgets',
    slug: 'electronics',
    iconName: 'Headphones',
    imageUrl: 'https://images.unsplash.com/photo-1505740420928-5e560c06d30e?w=300&auto=format&fit=crop&q=80',
    itemCount: 0,
  },
  {
    id: 'cat-home',
    name: 'Home & Living',
    slug: 'home-kitchen',
    iconName: 'Home',
    imageUrl: 'https://images.unsplash.com/photo-1583847268964-b28dc8f51f92?w=300&auto=format&fit=crop&q=80',
    itemCount: 0,
  },
  {
    id: 'cat-grocery',
    name: 'Grocery & Naturals',
    slug: 'grocery',
    iconName: 'ShoppingBag',
    imageUrl: 'https://images.unsplash.com/photo-1596040033229-a9821ebd058d?w=300&auto=format&fit=crop&q=80',
    itemCount: 0,
  },
  {
    id: 'cat-beauty',
    name: 'Beauty & Wellness',
    slug: 'beauty',
    iconName: 'Sparkles',
    imageUrl: 'https://images.unsplash.com/photo-1522337360788-8b13dee7a37e?w=300&auto=format&fit=crop&q=80',
    itemCount: 0,
  },
];

// Legacy storage key name scrubbed on logout / session change; checkout PII is NEVER written here.
export const PENDING_CHECKOUT_STORAGE_KEY = 'sarvex_pending_checkout_v1';

type SupabaseClientLike = NonNullable<ReturnType<typeof getSupabase>>;

let customSupabaseProvider: (() => SupabaseClientLike | null) | null = null;
function resolveSupabase(): SupabaseClientLike | null {
  return customSupabaseProvider ? customSupabaseProvider() : getSupabase();
}

function getStorageApi(): Storage | null {
  try {
    if (typeof window !== 'undefined' && window.localStorage) {
      return window.localStorage;
    }
    if (typeof localStorage !== 'undefined') {
      return localStorage;
    }
  } catch {
    // Browser storage may be unavailable or restricted.
  }
  return null;
}

function getEventBusTarget(): EventTarget | null {
  if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
    return window;
  }
  if (typeof globalThis !== 'undefined' && typeof (globalThis as any).addEventListener === 'function') {
    return globalThis as unknown as EventTarget;
  }
  return null;
}

// Keep retry idempotency keys strictly in-memory keyed by SHA-256 request digest.
// Customer name, phone, email, and delivery address are NEVER persisted in localStorage.
const checkoutIdempotencyKeys = new Map<string, string>();

async function fingerprintCheckoutRequest(value: unknown): Promise<string> {
  if (typeof crypto === 'undefined' || !crypto.subtle) {
    throw new Error('Secure checkout requires Web Crypto SHA-256 support.');
  }
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
}

export function clearCheckoutIdempotencyKey(): void {
  checkoutIdempotencyKeys.clear();
  const storage = getStorageApi();
  if (storage) {
    try {
      storage.removeItem(PENDING_CHECKOUT_STORAGE_KEY);
    } catch {
      // Storage may be disabled or throw in restricted contexts.
    }
  }
}

export interface MarketplaceState {
  currentUser: UserProfile | null;
  activeRole: UserRole;
  categories: Category[];
  banners: MarketplaceBanner[];
  sellers: Seller[];
  products: Product[];
  orders: Order[];
  sellerOrders: Order[];
  reviews: Review[];
  cart: CartItem[];
  wishlistIds: string[];
  addresses: CustomerAddress[];
  sellerPayouts: SellerPayout[];
  auditLogs: AdminAuditLog[];
  customerDirectory: CustomerSummary[];
  searchQuery: string;
  selectedCategory: string | null;
  marketplaceWritesEnabled: boolean;
  isLoading: boolean;
  syncError: string | null;
  roleNotice: string | null;
}

function loadInitialState(): MarketplaceState {
  return {
    currentUser: null,
    activeRole: 'customer',
    categories: INITIAL_CATEGORIES,
    banners: [],
    sellers: [],
    products: [],
    orders: [],
    sellerOrders: [],
    reviews: [],
    cart: [],
    wishlistIds: [],
    addresses: [],
    sellerPayouts: [],
    auditLogs: [],
    customerDirectory: [],
    searchQuery: '',
    selectedCategory: null,
    marketplaceWritesEnabled: false,
    isLoading: false,
    syncError: null,
    roleNotice: null,
  };
}

let globalState = loadInitialState();
const listeners = new Set<() => void>();

// Store-level concurrency, session epoch, and singleton listener state
let sessionEpoch = 1;
let authInvalidationEpoch = 1;
let syncGeneration = 0;
let roleRefreshGeneration = 0;
let activeSessionUserId: string | null = null;

let syncInFlight: Promise<void> | null = null;
let syncInFlightEpoch = 0;
let syncInFlightInvalidationEpoch = 0;

let activeAuthClient: SupabaseClientLike | null = null;
let unsubscribeAuthSubscription: (() => void) | null = null;
let configChangeListenerAttached = false;
let mountedHookConsumers = 0;

function notify() {
  listeners.forEach((listener) => listener());
}

function isEpochValid(capturedSessionEpoch: number, capturedInvalidationEpoch: number): boolean {
  return (
    capturedSessionEpoch === sessionEpoch &&
    capturedInvalidationEpoch === authInvalidationEpoch
  );
}

function invalidateAuthEpoch(clearUserId = true): void {
  sessionEpoch += 1;
  authInvalidationEpoch += 1;
  syncGeneration += 1;
  roleRefreshGeneration += 1;
  if (clearUserId) {
    activeSessionUserId = null;
  }
}

export function clearAuthenticatedSessionState(options: { clearRoleNotice?: boolean } = {}): void {
  activeSessionUserId = null;
  globalState.currentUser = null;
  globalState.activeRole = 'customer';
  globalState.cart = [];
  globalState.wishlistIds = [];
  globalState.orders = [];
  globalState.sellerOrders = [];
  globalState.addresses = [];
  globalState.sellerPayouts = [];
  globalState.auditLogs = [];
  globalState.customerDirectory = [];
  if (options.clearRoleNotice) {
    globalState.roleNotice = null;
  }
  clearCheckoutIdempotencyKey();
}

function recomputeCategoryCounts(categories: Category[], products: Product[]): Category[] {
  return categories.map((cat) => ({
    ...cat,
    itemCount: products.filter((p) => !p.isArchived && p.category === cat.slug).length,
  }));
}

function deriveRollupOrderStatus(statuses: OrderStatus[]): OrderStatus {
  if (statuses.length === 0) return 'placed';
  const active = statuses.filter((s) => s !== 'cancelled');
  if (active.length === 0) return 'cancelled';
  if (active.every((s) => s === 'delivered')) return 'delivered';
  if (active.every((s) => s === 'delivered' || s === 'out_for_delivery')) return 'out_for_delivery';
  if (active.every((s) => s === 'delivered' || s === 'out_for_delivery' || s === 'shipped')) return 'shipped';
  if (active.every((s) => s === 'delivered' || s === 'out_for_delivery' || s === 'shipped' || s === 'packed')) return 'packed';
  if (active.every((s) => s !== 'placed')) return 'confirmed';
  return 'placed';
}

function mapSellerRow(s: Record<string, any>): Seller {
  return {
    id: String(s.id),
    userId: String(s.owner_id || s.user_id || ''),
    storeName: String(s.shop_name || s.store_name || 'Store'),
    ownerName: String(s.owner_name || 'Verified Merchant'),
    phone: String(s.phone || ''),
    email: String(s.email || ''),
    city: String(s.city || 'India'),
    state: String(s.state || ''),
    pincode: String(s.pincode || ''),
    pickupAddress: String(s.pickup_address || ''),
    upiId: s.upi_id ? String(s.upi_id) : undefined,
    bankAccount: s.bank_account ? String(s.bank_account) : undefined,
    ifscCode: s.ifsc_code ? String(s.ifsc_code) : undefined,
    kycDocumentPath: s.kyc_document_path ? String(s.kyc_document_path) : undefined,
    status: (s.approval_status || s.status || 'pending') as SellerStatus,
    commissionRate: Number(s.commission_rate ?? 10),
    rating: Number(s.rating ?? 0),
    isArchived: Boolean(s.is_archived),
    archivedAt: s.archived_at ? String(s.archived_at) : undefined,
    createdAt: String(s.created_at || new Date().toISOString()),
  };
}

interface VerifiedRoleResolution {
  role: UserRole;
  adminRpcVerified: boolean;
}

// Resolve elevated UI roles ONLY through server-authoritative checks.
// customer_profiles.account_role is NEVER trusted for authorization, and
// archived seller shops never grant seller eligibility.
async function resolveVerifiedMarketplaceRoleWithStatus(
  supabase: SupabaseClientLike,
  userId: string
): Promise<VerifiedRoleResolution> {
  if (!supabase || !isUuid(userId)) {
    return { role: 'customer', adminRpcVerified: false };
  }

  let adminRpcVerified = false;
  try {
    const { data: isAdmin, error: adminError } = await supabase.rpc('is_sarvex_admin');
    if (!adminError) {
      adminRpcVerified = true;
      if (isAdmin === true) {
        return { role: 'admin', adminRpcVerified: true };
      }
    } else {
      return { role: 'customer', adminRpcVerified: false };
    }

    const { data: approvedShops, error: sellerError } = await supabase
      .from('seller_shops')
      .select('id, approval_status, is_archived')
      .eq('owner_id', userId)
      .eq('approval_status', 'approved');

    if (
      !sellerError &&
      Array.isArray(approvedShops) &&
      approvedShops.some(
        (shop: Record<string, unknown>) =>
          shop.approval_status === 'approved' && !Boolean(shop.is_archived)
      )
    ) {
      return { role: 'seller', adminRpcVerified: true };
    }
  } catch {
    // Missing migration, network failure, or denied query must fail closed to customer.
    return { role: 'customer', adminRpcVerified: false };
  }

  return { role: 'customer', adminRpcVerified };
}

export async function getVerifiedMarketplaceRole(
  supabase: SupabaseClientLike,
  userId: string
): Promise<UserRole> {
  const result = await resolveVerifiedMarketplaceRoleWithStatus(supabase, userId);
  return result.role;
}

export async function syncSupabase(options: { forceRestart?: boolean } = {}): Promise<void> {
  if (
    syncInFlight &&
    !options.forceRestart &&
    syncInFlightEpoch === sessionEpoch &&
    syncInFlightInvalidationEpoch === authInvalidationEpoch
  ) {
    return syncInFlight;
  }

  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const myGeneration = ++syncGeneration;

  const isStaleSync = () =>
    myGeneration !== syncGeneration ||
    !isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch);

  const runPromise = (async () => {
    const supabase = resolveSupabase();
    if (!supabase) {
      if (isStaleSync()) return;
      globalState.marketplaceWritesEnabled = false;
      clearAuthenticatedSessionState();
      globalState.isLoading = false;
      globalState.syncError = null;
      notify();
      return;
    }

    if (isStaleSync()) return;
    globalState.isLoading = true;
    globalState.syncError = null;
    notify();

    try {
      // 0. Check V4.1 fail-closed maintenance / write-freeze gate combined with compile-time lock
      const { data: runtimeStatus, error: runtimeErr } = await supabase.rpc('get_marketplace_runtime_status');
      if (isStaleSync()) return;
      globalState.marketplaceWritesEnabled = resolveEffectiveMarketplaceWritesEnabled(
        runtimeStatus,
        runtimeErr
      );

      // 1. Public approved store names via secured view (works for anon & authenticated buyers)
      const shopNameMap: Record<string, string> = {};
      const publicSellersMap = new Map<string, Seller>();

      const { data: publicSellers, error: publicSellersError } = await supabase
        .from('sellers')
        .select('*');
      if (isStaleSync()) return;
      if (!publicSellersError && publicSellers) {
        for (const row of publicSellers) {
          const mapped = mapSellerRow(row);
          shopNameMap[mapped.id] = mapped.storeName;
          publicSellersMap.set(mapped.id, mapped);
        }
      }

      // 2. Fetch active categories from DB (fall back cleanly if table is not yet populated)
      const { data: dbCategories, error: catError } = await supabase
        .from('categories')
        .select('*')
        .order('name', { ascending: true });
      if (isStaleSync()) return;
      const baseCategories: Category[] =
        !catError && dbCategories && dbCategories.length > 0
          ? dbCategories.map((c: Record<string, any>) => ({
              id: String(c.id),
              name: String(c.name),
              slug: String(c.slug),
              iconName: String(c.icon || 'LayoutGrid'),
              imageUrl: String(c.image_url || ''),
              itemCount: Number(c.item_count || 0),
            }))
          : INITIAL_CATEGORIES;

      // 3. Fetch marketplace banners (publicly reads active banners)
      const { data: dbBanners, error: bannerError } = await supabase
        .from('banners')
        .select('*')
        .order('sort_order', { ascending: true });
      if (isStaleSync()) return;
      if (!bannerError && dbBanners) {
        globalState.banners = dbBanners.map((b: Record<string, any>) => ({
          id: String(b.id),
          tag: String(b.tag || ''),
          title: String(b.title || ''),
          subtitle: String(b.subtitle || ''),
          featureText: b.feature_text ? String(b.feature_text) : undefined,
          ctaText: String(b.cta_text || 'Explore'),
          ctaAction: (b.cta_action || 'explore') as BannerCtaAction,
          ctaCategory: b.cta_category ? String(b.cta_category) : undefined,
          theme: (b.theme || 'blue') as BannerTheme,
          sortOrder: Number(b.sort_order ?? 0),
          isActive: Boolean(b.is_active),
          createdAt: String(b.created_at || new Date().toISOString()),
        }));
      } else {
        globalState.banners = [];
      }

      // 4. Fetch Products
      const { data: dbProducts, error: productsError } = await supabase
        .from('products')
        .select('*')
        .order('created_at', { ascending: false });
      if (isStaleSync()) return;
      if (productsError) throw productsError;

      const mappedProducts: Product[] = (dbProducts || []).map((p: Record<string, any>) => {
        const priceInr = Number(p.price_inr ?? p.price ?? 0);
        const discount = Number(p.discount_percent ?? 0);
        const explicitMrp = p.mrp !== null && p.mrp !== undefined ? Number(p.mrp) : 0;
        const calculatedMrp =
          explicitMrp > 0
            ? explicitMrp
            : discount > 0 && discount < 100
            ? Math.round(priceInr / (1 - discount / 100))
            : priceInr;

        return {
          id: String(p.id),
          sellerId: String(p.seller_shop_id ?? p.seller_id ?? ''),
          sellerName: shopNameMap[String(p.seller_shop_id)] || String(p.seller_name || 'Seller'),
          title: String(p.product_name ?? p.title ?? 'Untitled Product'),
          description: String(p.description || ''),
          category: String(p.category || 'general'),
          price: priceInr,
          mrp: calculatedMrp >= priceInr ? calculatedMrp : priceInr,
          stock: Number(p.stock_quantity ?? p.stock ?? 0),
          imageUrl: String(p.image_url || ''),
          badge: p.badge ? String(p.badge) : undefined,
          rating: Number(p.rating ?? 0),
          ratingCount: Number(p.rating_count ?? 0),
          isCodAvailable: true,
          isFeatured: Boolean(p.is_featured),
          isArchived: Boolean(p.is_archived),
          isArchivedByAdmin: Boolean(p.archived_by_admin),
          archivedAt: p.archived_at ? String(p.archived_at) : undefined,
          createdAt: String(p.created_at || new Date().toISOString()),
        };
      });

      globalState.products = mappedProducts;
      globalState.categories = recomputeCategoryCounts(baseCategories, mappedProducts);

      // 5. Fetch Reviews
      const { data: dbReviews, error: reviewsError } = await supabase
        .from('reviews')
        .select('*')
        .order('created_at', { ascending: false });
      if (isStaleSync()) return;
      if (reviewsError) throw reviewsError;

      globalState.reviews = (dbReviews || []).map((r: Record<string, any>) => ({
        id: String(r.id),
        productId: String(r.product_id),
        customerName: String(r.customer_name || 'Customer'),
        customerCity: r.customer_city ? String(r.customer_city) : '',
        rating: Number(r.rating ?? 0),
        title: String(r.title || ''),
        comment: String(r.comment || ''),
        isVerifiedBuyer: Boolean(r.is_verified_buyer),
        helpfulCount: Number(r.helpful_count || 0),
        createdAt: String(r.created_at || new Date().toISOString()),
      }));

      // 6. Auth Session & Server-Authoritative Role + User Hydration
      const { data: sessionData } = await supabase.auth.getSession();
      if (isStaleSync()) return;

      if (sessionData?.session?.user) {
        const authUser = sessionData.session.user;

        if (activeSessionUserId && activeSessionUserId !== authUser.id) {
          // User switched in storage without prior SIGNED_OUT — clear old session artifacts fail-closed
          clearAuthenticatedSessionState({ clearRoleNotice: true });
        }
        activeSessionUserId = authUser.id;

        const [{ data: profile }, roleResolution] = await Promise.all([
          supabase
            .from('customer_profiles')
            .select('*')
            .eq('owner_id', authUser.id)
            .maybeSingle(),
          resolveVerifiedMarketplaceRoleWithStatus(supabase, authUser.id),
        ]);
        if (isStaleSync()) return;

        // Server-authoritative role ONLY: customer_profiles.account_role is ignored for authorization.
        const assignedRole = roleResolution.role;
        globalState.currentUser = {
          id: authUser.id,
          email: authUser.email || profile?.email || '',
          fullName: profile?.display_name || authUser.email?.split('@')[0] || 'User',
          phone: profile?.phone || '',
          city: profile?.city || '',
          state: profile?.state || '',
          pincode: profile?.pincode || '',
          address: profile?.address || '',
          role: assignedRole,
          createdAt: authUser.created_at,
        };
        if (assignedRole === 'admin') {
          if (!['customer', 'seller', 'admin'].includes(globalState.activeRole)) {
            globalState.activeRole = assignedRole;
          }
        } else if (globalState.activeRole === 'admin') {
          globalState.activeRole = assignedRole;
        }

        // Load full seller_shops for owner (or all for admin), merged with public approved shops
        const { data: privateShops } = await supabase.from('seller_shops').select('*');
        if (isStaleSync()) return;
        if (privateShops) {
          for (const s of privateShops) {
            const mapped = mapSellerRow(s);
            publicSellersMap.set(mapped.id, mapped);
            shopNameMap[mapped.id] = mapped.storeName;
          }
          globalState.products = globalState.products.map((prod) => ({
            ...prod,
            sellerName: shopNameMap[prod.sellerId] || prod.sellerName,
          }));
        }
        globalState.sellers = Array.from(publicSellersMap.values());

        // Cart
        const { data: dbCart } = await supabase
          .from('cart_items')
          .select('product_id, quantity')
          .eq('owner_id', authUser.id);
        if (isStaleSync()) return;
        if (dbCart && dbCart.length > 0) {
          const syncedCart: CartItem[] = [];
          for (const item of dbCart) {
            const prod = globalState.products.find((p) => p.id === item.product_id && !p.isArchived);
            if (prod) syncedCart.push({ product: prod, quantity: Number(item.quantity) });
          }
          globalState.cart = syncedCart;
        } else {
          globalState.cart = [];
        }

        // Wishlist
        const { data: dbWishlist } = await supabase
          .from('wishlist_items')
          .select('product_id')
          .eq('owner_id', authUser.id);
        if (isStaleSync()) return;
        globalState.wishlistIds = (dbWishlist || []).map((w: Record<string, any>) => String(w.product_id));

        // Multiple delivery addresses
        const { data: dbAddresses, error: addrErr } = await supabase
          .from('customer_addresses')
          .select('*')
          .eq('owner_id', authUser.id)
          .order('is_default', { ascending: false })
          .order('created_at', { ascending: false });
        if (isStaleSync()) return;
        globalState.addresses =
          !addrErr && dbAddresses
            ? dbAddresses.map((a: Record<string, any>) => ({
                id: String(a.id),
                ownerId: String(a.owner_id),
                label: String(a.label || 'Home'),
                fullName: String(a.full_name || ''),
                phone: String(a.phone || ''),
                addressLine: String(a.address_line || ''),
                city: String(a.city || ''),
                state: String(a.state || ''),
                pincode: String(a.pincode || ''),
                isDefault: Boolean(a.is_default),
                createdAt: String(a.created_at || new Date().toISOString()),
              }))
            : [];

        // Personal/Buyer (or Admin global) Orders + Seller Fulfillment Orders
        const { data: dbOrders, error: ordersError } = await supabase
          .from('orders')
          .select('*')
          .order('created_at', { ascending: false });
        if (isStaleSync()) return;
        if (ordersError) throw ordersError;
        const orderIds = (dbOrders || []).map((order: any) => order.id);
        let dbOrderItems: any[] = [];
        if (orderIds.length > 0) {
          const { data: items, error: itemsError } = await supabase
            .from('order_items')
            .select('*')
            .in('order_id', orderIds);
          if (isStaleSync()) return;
          if (itemsError) throw itemsError;
          dbOrderItems = items || [];
        }
        globalState.orders = (dbOrders || []).map((order: any) => {
          const totalAmt = Number(order.total_amount || 0);
          const activeAmt =
            order.active_total_amount !== undefined && order.active_total_amount !== null
              ? Number(order.active_total_amount)
              : order.status === 'cancelled'
              ? 0
              : totalAmt;
          const cancelledAmt =
            order.cancelled_amount !== undefined && order.cancelled_amount !== null
              ? Number(order.cancelled_amount)
              : order.status === 'cancelled'
              ? totalAmt
              : 0;
          return {
            id: String(order.order_code || order.id),
            databaseId: String(order.id),
            customerId: String(order.customer_id || ''),
            customerName: String(order.customer_name || ''),
            customerPhone: String(order.customer_phone || ''),
            customerEmail: order.customer_email ? String(order.customer_email) : undefined,
            shippingAddress: String(order.shipping_address || ''),
            city: String(order.city || ''),
            state: String(order.state || ''),
            pincode: String(order.pincode || ''),
            items: dbOrderItems
              .filter((item) => item.order_id === order.id)
              .map((item) => ({
                id: String(item.id),
                productId: String(item.product_id || ''),
                sellerId: String(item.seller_shop_id || ''),
                title: String(item.product_name || ''),
                price: Number(item.price_inr || 0),
                quantity: Number(item.quantity || 0),
                imageUrl: String(item.image_url || ''),
                itemStatus: (item.item_status || order.status || 'placed') as OrderStatus,
                commissionRate: item.commission_rate !== undefined ? Number(item.commission_rate) : undefined,
                commissionAmount: item.commission_amount !== undefined ? Number(item.commission_amount) : undefined,
                sellerPayableAmount: item.seller_payable_amount !== undefined ? Number(item.seller_payable_amount) : undefined,
              })),
            totalAmount: totalAmt,
            activeTotalAmount: activeAmt,
            cancelledAmount: cancelledAmt,
            financialReconciliationStatus:
              order.financial_reconciliation_status === 'quarantined_legacy_mismatch'
                ? 'quarantined_legacy_mismatch'
                : 'reconciled',
            paymentMethod: 'cod' as const,
            status: (order.status || 'placed') as OrderStatus,
            statusHistory: [],
            createdAt: String(order.created_at || new Date().toISOString()),
          };
        });

        // Seller fulfillment orders require an approved AND non-archived seller shop
        const approvedActiveOwnedShop = globalState.sellers.find(
          (seller) =>
            seller.userId === authUser.id &&
            seller.status === 'approved' &&
            !seller.isArchived
        );

        if (approvedActiveOwnedShop) {
          const [{ data: sellerRows, error: sellerRowsError }, { data: sellerItemsRaw }] = await Promise.all([
            supabase.from('seller_order_items_view').select('*'),
            supabase
              .from('order_items')
              .select('id, commission_rate, commission_amount, seller_payable_amount, product_name, item_status')
              .eq('seller_shop_id', approvedActiveOwnedShop.id),
          ]);
          if (isStaleSync()) return;
          if (sellerRowsError) throw sellerRowsError;

          const itemFinancialMap = new Map<string, Record<string, any>>();
          for (const raw of sellerItemsRaw || []) {
            itemFinancialMap.set(String(raw.id), raw);
          }

          const grouped = new Map<string, any[]>();
          for (const row of sellerRows || []) {
            const rows = grouped.get(row.order_id) || [];
            rows.push(row);
            grouped.set(row.order_id, rows);
          }
          globalState.sellerOrders = Array.from(grouped.entries()).map(([orderId, rows]) => {
            const mappedItems: OrderItem[] = rows.map((item) => {
              const product = globalState.products.find((p) => p.id === item.product_id);
              const fin = itemFinancialMap.get(String(item.id));
              return {
                id: String(item.id),
                productId: String(item.product_id || ''),
                sellerId: String(item.seller_id || ''),
                title: String(item.product_name || fin?.product_name || product?.title || 'Order item'),
                price: Number(item.unit_price || 0),
                quantity: Number(item.quantity || 0),
                imageUrl: String(item.image_url || product?.imageUrl || ''),
                itemStatus: (item.item_status || 'placed') as OrderStatus,
                commissionRate: fin ? Number(fin.commission_rate ?? approvedActiveOwnedShop.commissionRate) : approvedActiveOwnedShop.commissionRate,
                commissionAmount: fin ? Number(fin.commission_amount ?? 0) : 0,
                sellerPayableAmount: fin
                  ? Number(fin.seller_payable_amount ?? item.item_subtotal ?? 0)
                  : Number(item.item_subtotal || 0),
              };
            });
            const activeSub = rows
              .filter((r) => r.item_status !== 'cancelled')
              .reduce((sum, item) => sum + Number(item.item_subtotal || 0), 0);
            const cancelledSub = rows
              .filter((r) => r.item_status === 'cancelled')
              .reduce((sum, item) => sum + Number(item.item_subtotal || 0), 0);
            const originalSub = Number((activeSub + cancelledSub).toFixed(2));
            return {
              id: orderId,
              databaseId: orderId,
              customerId: '',
              customerName: String(rows[0].delivery_name || ''),
              customerPhone: String(rows[0].delivery_phone || ''),
              shippingAddress: String(rows[0].delivery_address || ''),
              city: String(rows[0].delivery_city || ''),
              state: String(rows[0].delivery_state || ''),
              pincode: String(rows[0].delivery_pincode || ''),
              items: mappedItems,
              totalAmount: originalSub,
              activeTotalAmount: Number(activeSub.toFixed(2)),
              cancelledAmount: Number(cancelledSub.toFixed(2)),
              financialReconciliationStatus:
                rows[0].financial_reconciliation_status === 'quarantined_legacy_mismatch'
                  ? 'quarantined_legacy_mismatch'
                  : 'reconciled',
              paymentMethod: 'cod' as const,
              status: deriveRollupOrderStatus(mappedItems.map((i) => i.itemStatus || 'placed')),
              statusHistory: [],
              createdAt: String(rows[0].order_date || new Date().toISOString()),
            };
          });
        } else {
          globalState.sellerOrders = [];
        }

        // Seller payouts
        const { data: dbPayouts, error: payoutErr } = await supabase
          .from('seller_payouts')
          .select('*')
          .order('created_at', { ascending: false });
        if (isStaleSync()) return;
        globalState.sellerPayouts =
          !payoutErr && dbPayouts
            ? dbPayouts.map((p: Record<string, any>) => ({
                id: String(p.id),
                sellerShopId: String(p.seller_shop_id),
                grossAmount: Number(p.gross_amount || 0),
                commissionAmount: Number(p.commission_amount || 0),
                netPayable: Number(p.net_payable || 0),
                payoutStatus: (p.payout_status || 'pending') as PayoutStatus,
                referenceNote: p.reference_note ? String(p.reference_note) : undefined,
                settledAt: p.settled_at ? String(p.settled_at) : undefined,
                createdAt: String(p.created_at || new Date().toISOString()),
              }))
            : [];

        // Admin-only collections (Customer directory & Audit Logs) — only after verified admin RPC
        if (assignedRole === 'admin') {
          const [{ data: custRows }, { data: logRows }] = await Promise.all([
            supabase
              .from('customer_profiles')
              .select('*')
              .order('created_at', { ascending: false })
              .limit(100),
            supabase
              .from('admin_audit_logs')
              .select('*')
              .order('created_at', { ascending: false })
              .limit(100),
          ]);
          if (isStaleSync()) return;

          globalState.customerDirectory = (custRows || []).map((c: Record<string, any>) => ({
            id: String(c.id),
            ownerId: String(c.owner_id),
            displayName: String(c.display_name || 'Customer'),
            email: String(c.email || ''),
            phone: String(c.phone || ''),
            city: String(c.city || ''),
            state: String(c.state || ''),
            pincode: String(c.pincode || ''),
            accountRole: (c.account_role || 'customer') as UserRole,
            createdAt: String(c.created_at || new Date().toISOString()),
          }));

          globalState.auditLogs = (logRows || []).map((l: Record<string, any>) => ({
            id: String(l.id),
            actorId: l.actor_id ? String(l.actor_id) : undefined,
            actorRole: l.actor_role ? String(l.actor_role) : undefined,
            action: String(l.action || ''),
            targetTable: String(l.target_table || ''),
            targetId: l.target_id ? String(l.target_id) : undefined,
            details: l.details && typeof l.details === 'object' ? l.details : {},
            createdAt: String(l.created_at || new Date().toISOString()),
          }));
        } else {
          globalState.customerDirectory = [];
          globalState.auditLogs = [];
        }
      } else {
        globalState.sellers = Array.from(publicSellersMap.values());
        clearAuthenticatedSessionState();
      }
    } catch (err: any) {
      if (isStaleSync()) return;
      globalState.syncError = err?.message || 'Unable to sync live marketplace data from Supabase.';
      console.error('Supabase data sync failed. Marketplace data may be incomplete:', err);
    } finally {
      if (!isStaleSync()) {
        globalState.isLoading = false;
        notify();
      }
      if (myGeneration === syncGeneration) {
        syncInFlight = null;
      }
    }
  })();

  syncInFlight = runPromise;
  syncInFlightEpoch = capturedSessionEpoch;
  syncInFlightInvalidationEpoch = capturedInvalidationEpoch;
  return runPromise;
}

export async function refreshCurrentUserRole(forceFresh = true): Promise<boolean> {
  const supabase = resolveSupabase();
  if (!supabase) return false;

  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const myRoleGen = ++roleRefreshGeneration;

  const isRoleRefreshStale = () =>
    myRoleGen !== roleRefreshGeneration ||
    !isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch);

  try {
    // Always execute a live auth check + fresh server RPC verification when requested
    if (!forceFresh && isRoleRefreshStale()) return false;

    const { data: authData, error: authError } = await supabase.auth.getUser();
    if (isRoleRefreshStale()) return false;

    if (authError || !authData?.user || !isUuid(authData.user.id)) {
      clearAuthenticatedSessionState();
      notify();
      return false;
    }

    const userId = authData.user.id;
    if (activeSessionUserId && activeSessionUserId !== userId) {
      clearAuthenticatedSessionState({ clearRoleNotice: true });
    }
    activeSessionUserId = userId;

    const [profileRes, roleResolution] = await Promise.all([
      supabase
        .from('customer_profiles')
        .select('display_name, phone, city, state, pincode, address')
        .eq('owner_id', userId)
        .maybeSingle(),
      resolveVerifiedMarketplaceRoleWithStatus(supabase, userId),
    ]);
    if (isRoleRefreshStale()) return false;

    const realRole = roleResolution.adminRpcVerified ? roleResolution.role : 'customer';
    const profile = profileRes?.data;

    // Refresh owned seller shops when authenticated so shop approval / archive state stays current
    const { data: ownedShops } = await supabase
      .from('seller_shops')
      .select('*');
    if (isRoleRefreshStale()) return false;

    if (Array.isArray(ownedShops)) {
      const mergedMap = new Map<string, Seller>(
        globalState.sellers.map((s) => [s.id, s])
      );
      for (const s of ownedShops) {
        const mapped = mapSellerRow(s);
        mergedMap.set(mapped.id, mapped);
      }
      globalState.sellers = Array.from(mergedMap.values());
    }

    globalState.currentUser = {
      id: userId,
      email: authData.user.email || '',
      fullName: profile?.display_name || authData.user.email?.split('@')[0] || 'SARVEX User',
      phone: profile?.phone || '',
      city: profile?.city || '',
      state: profile?.state || '',
      pincode: profile?.pincode || '',
      address: profile?.address || '',
      role: realRole,
      createdAt: authData.user.created_at || new Date().toISOString(),
    };
    globalState.activeRole = realRole;
    notify();

    return roleResolution.adminRpcVerified;
  } catch (error) {
    if (!isRoleRefreshStale()) {
      // Fail closed: downgrade stale privilege if role check throws while authenticated
      if (globalState.currentUser) {
        globalState.currentUser = { ...globalState.currentUser, role: 'customer' };
      }
      globalState.activeRole = 'customer';
      notify();
    }
    console.warn('Could not refresh verified SARVEX role:', error);
    return false;
  }
}

// ============================================================================
// STORE-LEVEL SINGLETON AUTH & CONFIG LISTENER LIFECYCLE (F-03)
// ============================================================================

export function attachSingletonAuthListener(client: SupabaseClientLike | null): void {
  if (!client) {
    if (unsubscribeAuthSubscription) {
      try {
        unsubscribeAuthSubscription();
      } catch {
        // Ignore teardown errors from stale clients
      }
      unsubscribeAuthSubscription = null;
    }
    activeAuthClient = null;
    return;
  }

  // Already attached to this exact Supabase client instance: never create duplicates.
  if (client === activeAuthClient && unsubscribeAuthSubscription !== null) {
    return;
  }

  // Client replaced: strictly unsubscribe previous listener before subscribing new client.
  if (unsubscribeAuthSubscription) {
    try {
      unsubscribeAuthSubscription();
    } catch {
      // Ignore teardown errors from previous client
    }
    unsubscribeAuthSubscription = null;
  }
  activeAuthClient = client;

  const { data: authListener } = client.auth.onAuthStateChange(async (event, session) => {
    // Defense-in-depth: ignore callbacks dispatched by a previously superseded client
    if (client !== activeAuthClient) return;

    if (event === 'SIGNED_OUT') {
      invalidateAuthEpoch();
      clearAuthenticatedSessionState({ clearRoleNotice: true });
      notify();
      return;
    }

    if (event === 'SIGNED_IN' || event === 'TOKEN_REFRESHED' || event === 'USER_UPDATED') {
      const incomingUid = session?.user?.id || null;
      if (incomingUid && activeSessionUserId && incomingUid !== activeSessionUserId) {
        invalidateAuthEpoch(false);
        clearAuthenticatedSessionState({ clearRoleNotice: true });
        activeSessionUserId = incomingUid;
        notify();
        await syncSupabase({ forceRestart: true });
      } else {
        if (incomingUid) {
          activeSessionUserId = incomingUid;
        }
        await syncSupabase({ forceRestart: event === 'SIGNED_IN' });
      }
    }
  });

  unsubscribeAuthSubscription = () => {
    try {
      authListener?.subscription?.unsubscribe();
    } catch {
      // Ignore unsubscribe errors during cleanup
    }
  };
}

export function handleSupabaseConfigChange(): void {
  invalidateAuthEpoch();
  globalState.marketplaceWritesEnabled = false;
  clearAuthenticatedSessionState({ clearRoleNotice: true });
  attachSingletonAuthListener(resolveSupabase());
  notify();
  void syncSupabase({ forceRestart: true });
}

export function ensureMarketplaceStoreListeners(): void {
  const target = getEventBusTarget();
  if (target && !configChangeListenerAttached) {
    target.addEventListener('sarvex:supabase_config_changed', handleSupabaseConfigChange);
    configChangeListenerAttached = true;
  }
  attachSingletonAuthListener(resolveSupabase());
}

export function teardownMarketplaceStoreListeners(): void {
  mountedHookConsumers = 0;
  const target = getEventBusTarget();
  if (target && configChangeListenerAttached) {
    target.removeEventListener('sarvex:supabase_config_changed', handleSupabaseConfigChange);
    configChangeListenerAttached = false;
  }
  attachSingletonAuthListener(null);
}

// ============================================================================
// STANDALONE ACTION EXPORTS (Shared by useMarketplace hook & unit tests)
// ============================================================================

export function clearRoleNotice(): void {
  globalState.roleNotice = null;
  notify();
}

// Role switching (never uses window.alert)
export function setActiveRole(role: UserRole): void {
  if (role === 'admin' && globalState.currentUser?.role !== 'admin') {
    globalState.roleNotice =
      'Access restricted: Only verified administrators on the server allowlist can open Central Admin Operations.';
    notify();
    return;
  }
  globalState.roleNotice = null;
  globalState.activeRole = role;
  notify();
}

export async function loginUserWithSupabase(
  email: string,
  password?: string,
  isSignUp = false,
  fullName = '',
  phone = '',
  _requestedRole: UserRole = 'customer'
): Promise<{ success: boolean; message: string }> {
  const supabase = resolveSupabase();
  const capturedInvalidationEpoch = authInvalidationEpoch;

  if (isSignUp && !isMarketplaceWritesAllowed()) {
    return {
      success: false,
      message: 'New account registration is paused while marketplace writes are frozen.',
    };
  }

  if (supabase && password) {
    try {
      if (isSignUp) {
        const { data: authData, error: authErr } = await supabase.auth.signUp({
          email: email.trim(),
          password: password.trim(),
          options: {
            data: {
              display_name: fullName.trim() || email.split('@')[0],
              phone: phone.trim(),
            },
          },
        });
        if (authInvalidationEpoch !== capturedInvalidationEpoch) {
          return { success: false, message: 'Session invalidated while creating account.' };
        }
        if (authErr) {
          return { success: false, message: authErr.message };
        }

        const userId = authData.user?.id;
        if (userId) {
          if (!isMarketplaceWritesAllowed()) {
            await supabase.auth.signOut().catch(() => undefined);
            return {
              success: false,
              message: 'New account registration is paused while marketplace writes are frozen.',
            };
          }

          const safeRole: UserRole = 'customer';
          const { error: profileError } = await supabase.from('customer_profiles').upsert(
            {
              id: generateUuid(),
              owner_id: userId,
              display_name: fullName.trim() || email.split('@')[0],
              email: email.trim(),
              phone: phone.trim(),
              account_role: safeRole,
            },
            { onConflict: 'owner_id' }
          );
          if (authInvalidationEpoch !== capturedInvalidationEpoch) {
            return { success: false, message: 'Session invalidated while saving profile.' };
          }
          if (profileError) {
            await supabase.auth.signOut().catch(() => undefined);
            return {
              success: false,
              message: `Account profile was not saved: ${profileError.message}`,
            };
          }

          activeSessionUserId = userId;
          await syncSupabase({ forceRestart: true });
          if (authInvalidationEpoch !== capturedInvalidationEpoch) {
            return { success: false, message: 'Session invalidated while loading account state.' };
          }
          return { success: true, message: 'Account created successfully in Supabase!' };
        }
        return {
          success: true,
          message: 'Confirmation email sent! Verify your email to sign in.',
        };
      } else {
        const { data: authData, error: authErr } = await supabase.auth.signInWithPassword({
          email: email.trim(),
          password: password.trim(),
        });
        if (authInvalidationEpoch !== capturedInvalidationEpoch) {
          return { success: false, message: 'Session was reset while signing in.' };
        }
        if (authErr) {
          return { success: false, message: authErr.message };
        }

        if (authData.user?.id) {
          if (activeSessionUserId && activeSessionUserId !== authData.user.id) {
            sessionEpoch += 1;
            clearAuthenticatedSessionState({ clearRoleNotice: true });
          }
          activeSessionUserId = authData.user.id;
          await syncSupabase({ forceRestart: true });
          if (authInvalidationEpoch !== capturedInvalidationEpoch) {
            return { success: false, message: 'Session was signed out before hydration completed.' };
          }
          return { success: true, message: 'Welcome back to SARVEX India!' };
        }
      }
    } catch (err: any) {
      return { success: false, message: err?.message || 'Authentication error.' };
    }
  }

  return {
    success: false,
    message: supabase
      ? 'Password is required for Supabase authentication.'
      : 'Supabase is not configured. Connect Supabase before signing in or creating an account.',
  };
}

export async function logoutUser(): Promise<void> {
  // Synchronously advance epochs and scrub all user state before network signOut
  // so any in-flight sync, role refresh, or mutation fails closed cleanly.
  invalidateAuthEpoch();
  clearAuthenticatedSessionState({ clearRoleNotice: true });
  notify();

  const supabase = resolveSupabase();
  if (supabase) {
    try {
      await supabase.auth.signOut();
    } catch (e) {
      console.warn('SignOut error:', e);
    }
  }
}

export async function updateCustomerProfile(updates: {
  fullName: string;
  phone: string;
  city?: string;
  state?: string;
  pincode?: string;
  address?: string;
}): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const user = globalState.currentUser;
  if (!supabase || !user || !isUuid(user.id)) {
    throw new Error('Sign in and connect Supabase to save your profile.');
  }

  const { error } = await supabase
    .from('customer_profiles')
    .update({
      display_name: updates.fullName.trim(),
      phone: updates.phone.trim(),
      city: updates.city?.trim() || null,
      state: updates.state?.trim() || null,
      pincode: updates.pincode?.trim() || null,
      address: updates.address?.trim() || null,
    })
    .eq('owner_id', user.id);

  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while saving profile.');
  }
  if (error) throw new Error(`Could not save profile: ${error.message}`);

  globalState.currentUser = {
    ...user,
    fullName: updates.fullName.trim(),
    phone: updates.phone.trim(),
    city: updates.city?.trim() || '',
    state: updates.state?.trim() || '',
    pincode: updates.pincode?.trim() || '',
    address: updates.address?.trim() || '',
  };
  notify();
}

export async function saveCustomerAddress(addr: {
  id?: string;
  label: string;
  fullName: string;
  phone: string;
  addressLine: string;
  city: string;
  state: string;
  pincode: string;
  isDefault: boolean;
}): Promise<CustomerAddress> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const ownerId = globalState.currentUser?.id;
  if (!supabase || !ownerId || !isUuid(ownerId)) {
    throw new Error('Sign in and connect Supabase to save a delivery address.');
  }

  const addressId = addr.id && isUuid(addr.id) ? addr.id : generateUuid();
  const payload = {
    id: addressId,
    owner_id: ownerId,
    label: addr.label.trim() || 'Home',
    full_name: addr.fullName.trim(),
    phone: addr.phone.trim(),
    address_line: addr.addressLine.trim(),
    city: addr.city.trim(),
    state: addr.state.trim(),
    pincode: addr.pincode.trim(),
    is_default: addr.isDefault,
  };

  const { data, error } = await supabase
    .from('customer_addresses')
    .upsert(payload, { onConflict: 'id' })
    .select('*')
    .single();

  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while saving address.');
  }
  if (error) throw new Error(`Could not save address: ${error.message}`);

  const saved: CustomerAddress = {
    id: String(data.id),
    ownerId: String(data.owner_id),
    label: String(data.label),
    fullName: String(data.full_name),
    phone: String(data.phone),
    addressLine: String(data.address_line),
    city: String(data.city),
    state: String(data.state),
    pincode: String(data.pincode),
    isDefault: Boolean(data.is_default),
    createdAt: String(data.created_at || new Date().toISOString()),
  };

  const others = globalState.addresses
    .filter((a) => a.id !== saved.id)
    .map((a) => (saved.isDefault ? { ...a, isDefault: false } : a));
  globalState.addresses = [saved, ...others];
  notify();
  return saved;
}

export async function deleteCustomerAddress(addressId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const ownerId = globalState.currentUser?.id;
  if (!supabase || !ownerId || !isUuid(addressId)) {
    throw new Error('Unable to delete address.');
  }
  const { error } = await supabase
    .from('customer_addresses')
    .delete()
    .eq('id', addressId)
    .eq('owner_id', ownerId);
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while deleting address.');
  }
  if (error) throw new Error(`Address deletion failed: ${error.message}`);
  globalState.addresses = globalState.addresses.filter((a) => a.id !== addressId);
  notify();
}

export function setSearchQuery(query: string): void {
  globalState.searchQuery = query;
  notify();
}

export function setSelectedCategory(catSlug: string | null): void {
  globalState.selectedCategory = catSlug;
  notify();
}

// Cart actions: DB-first fail-closed (never mutate local state when frozen or disconnected)
export async function addToCart(product: Product, quantity = 1): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const userId = globalState.currentUser?.id;
  if (!supabase || !userId || !isUuid(userId)) {
    throw new Error('Sign in and connect Supabase to add items to your cart.');
  }
  const productShop = globalState.sellers.find((s) => s.id === product.sellerId);
  if (product.isArchived || productShop?.isArchived) {
    throw new Error('This product or its seller store has been archived and is unavailable for purchase.');
  }

  const existingIndex = globalState.cart.findIndex((item) => item.product.id === product.id);
  const currentQty = existingIndex > -1 ? globalState.cart[existingIndex].quantity : 0;
  const newQty = Math.min(product.stock, currentQty + quantity);
  if (newQty <= 0) {
    throw new Error('This item is currently out of stock.');
  }

  const { error } = await supabase.from('cart_items').upsert(
    {
      id: generateUuid(),
      owner_id: userId,
      product_id: product.id,
      quantity: newQty,
    },
    { onConflict: 'owner_id,product_id' }
  );
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while updating cart.');
  }
  if (error) {
    throw new Error(`Could not save cart item: ${error.message}`);
  }

  const freshIndex = globalState.cart.findIndex((item) => item.product.id === product.id);
  if (freshIndex > -1) {
    globalState.cart = globalState.cart.map((item, idx) =>
      idx === freshIndex ? { ...item, quantity: newQty } : item
    );
  } else {
    globalState.cart = [...globalState.cart, { product, quantity: newQty }];
  }
  notify();
}

export async function updateCartQuantity(productId: string, quantity: number): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const userId = globalState.currentUser?.id;
  if (!supabase || !userId || !isUuid(userId)) {
    throw new Error('Sign in and connect Supabase to update your cart.');
  }

  const existing = globalState.cart.find((i) => i.product.id === productId);
  const clampedQty = existing ? Math.min(existing.product.stock, quantity) : quantity;

  if (clampedQty <= 0) {
    const { error } = await supabase
      .from('cart_items')
      .delete()
      .eq('owner_id', userId)
      .eq('product_id', productId);
    if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
      throw new Error('Session changed while updating cart.');
    }
    if (error) throw new Error(`Could not remove cart item: ${error.message}`);
    globalState.cart = globalState.cart.filter((item) => item.product.id !== productId);
  } else {
    const { error } = await supabase
      .from('cart_items')
      .update({ quantity: clampedQty })
      .eq('owner_id', userId)
      .eq('product_id', productId);
    if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
      throw new Error('Session changed while updating cart.');
    }
    if (error) throw new Error(`Could not update cart quantity: ${error.message}`);
    globalState.cart = globalState.cart.map((item) =>
      item.product.id === productId ? { ...item, quantity: clampedQty } : item
    );
  }
  notify();
}

export async function removeFromCart(productId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const userId = globalState.currentUser?.id;
  if (!supabase || !userId || !isUuid(userId)) {
    throw new Error('Sign in and connect Supabase to update your cart.');
  }

  const { error } = await supabase
    .from('cart_items')
    .delete()
    .eq('owner_id', userId)
    .eq('product_id', productId);
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while removing cart item.');
  }
  if (error) throw new Error(`Could not remove cart item: ${error.message}`);

  globalState.cart = globalState.cart.filter((item) => item.product.id !== productId);
  notify();
}

export async function clearCart(): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const userId = globalState.currentUser?.id;
  if (!supabase || !userId || !isUuid(userId)) {
    throw new Error('Sign in and connect Supabase to clear your cart.');
  }

  const { error } = await supabase
    .from('cart_items')
    .delete()
    .eq('owner_id', userId);
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while clearing cart.');
  }
  if (error) throw new Error(`Could not clear cart: ${error.message}`);

  globalState.cart = [];
  notify();
}

export async function toggleWishlist(productId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const userId = globalState.currentUser?.id;
  if (!supabase || !userId || !isUuid(userId)) {
    throw new Error('Sign in and connect Supabase to manage your wishlist.');
  }

  const isNowSaved = !globalState.wishlistIds.includes(productId);
  if (isNowSaved) {
    const { error } = await supabase.from('wishlist_items').upsert(
      {
        id: generateUuid(),
        owner_id: userId,
        product_id: productId,
      },
      { onConflict: 'owner_id,product_id', ignoreDuplicates: true }
    );
    if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
      throw new Error('Session changed while updating wishlist.');
    }
    if (error) throw new Error(`Could not save wishlist item: ${error.message}`);
    if (!globalState.wishlistIds.includes(productId)) {
      globalState.wishlistIds = [...globalState.wishlistIds, productId];
    }
  } else {
    const { error } = await supabase
      .from('wishlist_items')
      .delete()
      .eq('owner_id', userId)
      .eq('product_id', productId);
    if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
      throw new Error('Session changed while updating wishlist.');
    }
    if (error) throw new Error(`Could not remove wishlist item: ${error.message}`);
    globalState.wishlistIds = globalState.wishlistIds.filter((id) => id !== productId);
  }
  notify();
}

export async function placeOrder(orderData: {
  customerName: string;
  customerPhone: string;
  customerEmail?: string;
  shippingAddress: string;
  city: string;
  state: string;
  pincode: string;
}): Promise<Order> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;

  const supabase = resolveSupabase();
  const customerId = globalState.currentUser?.id;
  if (!supabase) {
    throw new Error('Supabase is not connected. Order placement is disabled until the real database is configured.');
  }
  if (!customerId || !isUuid(customerId)) {
    throw new Error('Authentication required: Please log in or create an account to place a Cash on Delivery order.');
  }

  const { data: sessionData, error: sessionError } = await supabase.auth.getSession();
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while placing order.');
  }
  if (sessionError || !sessionData?.session?.user || sessionData.session.user.id !== customerId) {
    throw new Error('Your SARVEX session could not be verified. Please sign in again.');
  }

  const customerName = orderData.customerName.trim();
  const customerPhone = orderData.customerPhone.trim();
  const customerEmail = orderData.customerEmail?.trim() || '';
  const shippingAddress = orderData.shippingAddress.trim();
  const city = orderData.city.trim();
  const state = orderData.state.trim();
  const pincode = orderData.pincode.trim();

  if (!customerName || customerName.length > 100) {
    throw new Error('Please enter your name (maximum 100 characters).');
  }
  if (!/^[0-9]{10}$/.test(customerPhone)) {
    throw new Error('Please enter a valid 10-digit Indian mobile number.');
  }
  if (shippingAddress.length < 5 || shippingAddress.length > 300) {
    throw new Error('Delivery address must be between 5 and 300 characters.');
  }
  if (!city || city.length > 100 || !state || state.length > 100) {
    throw new Error('Please enter a valid city and state.');
  }
  if (!/^[1-9][0-9]{5}$/.test(pincode)) {
    throw new Error('Please enter a valid 6-digit Indian PIN code.');
  }
  if (
    customerEmail &&
    (customerEmail.length > 150 ||
      !/^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$/.test(customerEmail))
  ) {
    throw new Error('Please enter a valid email address.');
  }

  const cartSnapshot = globalState.cart.map((item) => ({
    product: item.product,
    quantity: item.quantity,
  }));
  if (cartSnapshot.length < 1 || cartSnapshot.length > 50) {
    throw new Error('Your cart must contain between 1 and 50 products.');
  }
  for (const item of cartSnapshot) {
    if (
      !isUuid(item.product.id) ||
      !Number.isInteger(item.quantity) ||
      item.quantity < 1 ||
      item.quantity > 50
    ) {
      throw new Error('Your cart contains an invalid product or quantity. Please refresh your cart.');
    }
    const shop = globalState.sellers.find((s) => s.id === item.product.sellerId);
    if (
      item.product.isArchived ||
      Boolean(shop?.isArchived) ||
      (shop && shop.status !== 'approved')
    ) {
      throw new Error('Remove archived products or products from inactive/archived stores before placing an order.');
    }
  }

  const rpcItems = cartSnapshot.map((c) => ({
    product_id: c.product.id,
    quantity: c.quantity,
  }));

  const requestFingerprint = await fingerprintCheckoutRequest({
    customerId,
    customerName,
    customerPhone,
    customerEmail,
    shippingAddress,
    city,
    state,
    pincode,
    items: rpcItems,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while placing order.');
  }

  let idempotencyKey = checkoutIdempotencyKeys.get(requestFingerprint);
  if (!idempotencyKey) {
    idempotencyKey = generateUuid();
    checkoutIdempotencyKeys.set(requestFingerprint, idempotencyKey);
  }

  const { data: rpcRes, error: rpcErr } = await supabase.rpc('place_sarvex_order', {
    p_customer_name: customerName,
    p_customer_phone: customerPhone,
    p_customer_email: customerEmail || null,
    p_shipping_address: shippingAddress,
    p_city: city,
    p_state: state,
    p_pincode: pincode,
    p_items: rpcItems,
    p_idempotency_key: idempotencyKey,
  });

  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while placing order.');
  }
  if (rpcErr) {
    // Retain idempotency key so identical retries recover cleanly if commit succeeded before network drop.
    throw new Error(rpcErr.message || 'Server order validation failed. Please check stock and seller approval.');
  }

  const result = rpcRes as {
    success?: boolean;
    order_id?: string;
    order_code?: string;
    total_amount?: number | string;
    active_total_amount?: number | string;
    cancelled_amount?: number | string;
    status?: string;
    error?: string;
  } | null;

  if (
    !result?.success ||
    !isUuid(result.order_id) ||
    typeof result.order_code !== 'string' ||
    !result.order_code.trim()
  ) {
    throw new Error(result?.error || 'The database did not confirm the order. No local order was created.');
  }

  const totalAmount = Number(result.total_amount);
  if (!Number.isFinite(totalAmount) || totalAmount <= 0 || result.status !== 'placed') {
    throw new Error('SARVEX returned an invalid order confirmation. Please check My Orders before retrying.');
  }

  checkoutIdempotencyKeys.delete(requestFingerprint);

  const orderItems: OrderItem[] = cartSnapshot.map((c) => ({
    id: generateUuid(),
    productId: c.product.id,
    sellerId: c.product.sellerId,
    title: c.product.title,
    price: c.product.price,
    quantity: c.quantity,
    imageUrl: c.product.imageUrl,
  }));

  const newOrder: Order = {
    id: result.order_code,
    databaseId: result.order_id,
    customerId,
    customerName,
    customerPhone,
    customerEmail: customerEmail || undefined,
    shippingAddress,
    city,
    state,
    pincode,
    items: orderItems,
    totalAmount,
    activeTotalAmount:
      result.active_total_amount !== undefined && result.active_total_amount !== null
        ? Number(result.active_total_amount)
        : totalAmount,
    cancelledAmount:
      result.cancelled_amount !== undefined && result.cancelled_amount !== null
        ? Number(result.cancelled_amount)
        : 0,
    financialReconciliationStatus: 'reconciled',
    paymentMethod: 'cod',
    status: 'placed',
    statusHistory: [
      {
        status: 'placed',
        timestamp: new Date().toISOString(),
        note: 'Order placed successfully with Cash on Delivery (COD).',
      },
    ],
    createdAt: new Date().toISOString(),
  };

  cartSnapshot.forEach((c) => {
    const prod = globalState.products.find((p) => p.id === c.product.id);
    if (prod) {
      prod.stock = Math.max(0, prod.stock - c.quantity);
    }
  });

  globalState.orders = [
    newOrder,
    ...globalState.orders.filter((existing) => existing.databaseId !== newOrder.databaseId),
  ];
  globalState.cart = [];
  notify();

  void syncSupabase();
  return newOrder;
}

export async function cancelOrder(orderId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase) throw new Error('Supabase is not connected.');
  const order = globalState.orders.find((o) => o.id === orderId || o.databaseId === orderId);
  if (!order || !order.databaseId || !isUuid(order.databaseId)) {
    throw new Error('Valid database order reference is required to cancel.');
  }
  const { data, error } = await supabase.rpc('cancel_sarvex_order', {
    p_order_id: order.databaseId,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while cancelling order.');
  }
  if (error) throw new Error(error.message || 'Order cancellation failed.');
  if (!data?.success) throw new Error('Order cancellation was not confirmed.');
  order.status = 'cancelled';
  order.activeTotalAmount = Number(data.active_total_amount ?? 0);
  order.cancelledAmount = Number(data.cancelled_amount ?? order.totalAmount);
  order.items = order.items.map((it) => ({ ...it, itemStatus: 'cancelled' }));
  const matchingSellerOrder = globalState.sellerOrders.find(
    (o) => o.id === order.databaseId || o.databaseId === order.databaseId
  );
  if (matchingSellerOrder) {
    matchingSellerOrder.status = 'cancelled';
    matchingSellerOrder.activeTotalAmount = 0;
    matchingSellerOrder.cancelledAmount = matchingSellerOrder.totalAmount;
    matchingSellerOrder.items = matchingSellerOrder.items.map((it) => ({ ...it, itemStatus: 'cancelled' }));
  }
  notify();
  void syncSupabase();
}

export async function cancelOrderItem(orderItemId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase) throw new Error('Supabase is not connected.');
  if (!isUuid(orderItemId)) {
    throw new Error('Valid database order item UUID is required.');
  }
  const { data, error } = await supabase.rpc('cancel_sarvex_order_item', {
    p_order_item_id: orderItemId,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while cancelling order item.');
  }
  if (error) throw new Error(error.message || 'Order item cancellation failed.');
  if (!data?.success) throw new Error('Order item cancellation was not confirmed.');

  for (const parentOrder of [...globalState.orders, ...globalState.sellerOrders]) {
    if (!parentOrder.items.some((it) => it.id === orderItemId)) continue;
    parentOrder.items = parentOrder.items.map((it) =>
      it.id === orderItemId ? { ...it, itemStatus: 'cancelled' } : it
    );
    if (data.order_status && globalState.orders.includes(parentOrder)) {
      parentOrder.status = data.order_status as OrderStatus;
    } else {
      parentOrder.status = deriveRollupOrderStatus(
        parentOrder.items.map((i) => i.itemStatus || 'placed')
      );
    }
    if (globalState.orders.includes(parentOrder)) {
      if (data.active_total_amount !== undefined) {
        parentOrder.activeTotalAmount = Number(data.active_total_amount);
      }
      if (data.cancelled_amount !== undefined) {
        parentOrder.cancelledAmount = Number(data.cancelled_amount);
      }
    }
  }
  notify();
  void syncSupabase();
}

export async function updateOrderItemsStatus(
  itemIds: string[],
  nextStatus: OrderStatus,
  note?: string
): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase) throw new Error('Supabase is not connected. Order status cannot be changed offline.');
  const validIds = itemIds.filter(isUuid);
  if (validIds.length === 0) {
    throw new Error('No valid database order-item UUIDs were supplied.');
  }
  if (nextStatus === 'cancelled') {
    throw new Error('Cancellation must use the stock-restoring cancelOrderItem or cancelOrder RPC.');
  }

  const { data, error } = await supabase.rpc('update_sarvex_order_items_status', {
    p_item_ids: validIds,
    p_next_status: nextStatus,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while updating order item status.');
  }
  if (error) throw new Error(`Order item status update failed: ${error.message}`);
  if (!data?.success) throw new Error('The database did not confirm the order item status update.');

  const statusLabels: Record<OrderStatus, string> = {
    placed: 'Order placed with Cash on Delivery',
    confirmed: 'Seller verified & confirmed package',
    packed: 'Package packed for dispatch',
    shipped: 'Marked as shipped',
    out_for_delivery: 'Marked out for delivery',
    delivered: 'Marked as delivered',
    cancelled: 'Order item cancelled',
  };

  const touchedSet = new Set(validIds);
  for (const ord of [...globalState.orders, ...globalState.sellerOrders]) {
    if (!ord.items.some((i) => touchedSet.has(i.id))) continue;
    ord.items = ord.items.map((it) =>
      touchedSet.has(it.id) ? { ...it, itemStatus: nextStatus } : it
    );
    ord.status = deriveRollupOrderStatus(ord.items.map((i) => i.itemStatus || 'placed'));
    ord.statusHistory.push({
      status: nextStatus,
      timestamp: new Date().toISOString(),
      note: note || statusLabels[nextStatus],
    });
  }
  notify();
  void syncSupabase();
}

export async function updateOrderStatus(
  orderId: string,
  nextStatus: OrderStatus,
  note?: string
): Promise<void> {
  assertMarketplaceWritesEnabled();
  const order =
    globalState.orders.find((item) => item.id === orderId || item.databaseId === orderId) ||
    globalState.sellerOrders.find((item) => item.id === orderId || item.databaseId === orderId);
  if (!order) throw new Error('Order not found in the current database-backed state.');
  const isAdmin = globalState.currentUser?.role === 'admin';
  const currentApprovedSeller = globalState.sellers.find(
    (s) =>
      s.userId === globalState.currentUser?.id &&
      s.status === 'approved' &&
      !s.isArchived
  );

  const eligibleItemIds = order.items
    .filter((item) => {
      const st = item.itemStatus || 'placed';
      if (st === 'cancelled' || st === 'delivered' || st === nextStatus) return false;
      if (!isUuid(item.id)) return false;
      if (isAdmin) {
        return (
          (st === 'placed' && ['confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered'].includes(nextStatus)) ||
          (st === 'confirmed' && ['packed', 'shipped', 'out_for_delivery', 'delivered'].includes(nextStatus)) ||
          (st === 'packed' && ['shipped', 'out_for_delivery', 'delivered'].includes(nextStatus)) ||
          (st === 'shipped' && ['out_for_delivery', 'delivered'].includes(nextStatus)) ||
          (st === 'out_for_delivery' && nextStatus === 'delivered')
        );
      }
      if (!currentApprovedSeller || item.sellerId !== currentApprovedSeller.id) return false;
      return (
        (st === 'placed' && nextStatus === 'confirmed') ||
        (st === 'confirmed' && nextStatus === 'packed') ||
        (st === 'packed' && nextStatus === 'shipped')
      );
    })
    .map((item) => item.id);

  if (eligibleItemIds.length === 0) {
    throw new Error(`No eligible order items can advance to "${nextStatus.replace(/_/g, ' ')}".`);
  }
  await updateOrderItemsStatus(eligibleItemIds, nextStatus, note);
}

export async function uploadProductImage(file: File): Promise<string> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const ownerId = globalState.currentUser?.id;
  if (!supabase || !ownerId || !isUuid(ownerId)) {
    throw new Error('Sign in and connect Supabase before uploading product images.');
  }
  const activeOwnedShop = globalState.sellers.find(
    (s) => s.userId === ownerId && s.status === 'approved' && !s.isArchived
  );
  if (!activeOwnedShop && globalState.currentUser?.role !== 'admin') {
    throw new Error('An approved, active seller shop is required before uploading product images.');
  }
  const allowedTypes = ['image/jpeg', 'image/png', 'image/webp', 'image/gif'];
  if (!allowedTypes.includes(file.type)) {
    throw new Error('Only JPG, PNG, WebP, or GIF images are allowed.');
  }
  if (file.size > 5 * 1024 * 1024) {
    throw new Error('Image size must not exceed 5 MB.');
  }
  const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '');
  const objectPath = `${ownerId}/${generateUuid()}.${ext || 'jpg'}`;
  const { error } = await supabase.storage
    .from('product-images')
    .upload(objectPath, file, { upsert: false, contentType: file.type });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while uploading product image.');
  }
  if (error) throw new Error(`Image upload failed: ${error.message}`);

  const { data } = supabase.storage.from('product-images').getPublicUrl(objectPath);
  if (!data?.publicUrl) throw new Error('Could not resolve uploaded product image URL.');
  return data.publicUrl;
}

export async function uploadKycDocument(file: File, sellerId?: string): Promise<string> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const ownerId = globalState.currentUser?.id;
  if (!supabase || !ownerId || !isUuid(ownerId)) {
    throw new Error('Sign in and connect Supabase before uploading KYC documents.');
  }
  const ownsArchivedShop = globalState.sellers.some(
    (s) => s.userId === ownerId && Boolean(s.isArchived)
  );
  if (ownsArchivedShop && globalState.currentUser?.role !== 'admin') {
    throw new Error('Archived seller stores cannot upload KYC documents.');
  }
  const allowedTypes = ['application/pdf', 'image/jpeg', 'image/png', 'image/webp'];
  if (!allowedTypes.includes(file.type)) {
    throw new Error('Only PDF, JPG, PNG, or WebP KYC documents are permitted.');
  }
  if (file.size > 10 * 1024 * 1024) {
    throw new Error('KYC document size must not exceed 10 MB.');
  }
  const ext = (file.name.split('.').pop() || 'pdf').toLowerCase().replace(/[^a-z0-9]/g, '');
  const objectPath = `${ownerId}/kyc-${generateUuid()}.${ext || 'pdf'}`;
  const { error } = await supabase.storage
    .from('seller-kyc-documents')
    .upload(objectPath, file, { upsert: false, contentType: file.type });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while uploading KYC document.');
  }
  if (error) throw new Error(`KYC upload failed: ${error.message}`);

  if (sellerId && isUuid(sellerId)) {
    const { error: updateErr } = await supabase
      .from('seller_shops')
      .update({ kyc_document_path: objectPath })
      .eq('id', sellerId)
      .eq('owner_id', ownerId);
    if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
      throw new Error('Session changed while linking KYC document.');
    }
    if (updateErr) throw new Error(`KYC reference could not be saved: ${updateErr.message}`);
    const seller = globalState.sellers.find((s) => s.id === sellerId);
    if (seller) seller.kycDocumentPath = objectPath;
    notify();
  }

  return objectPath;
}

export async function getKycDocumentSignedUrl(objectPath: string): Promise<string> {
  const supabase = resolveSupabase();
  if (!supabase || !objectPath) {
    throw new Error('Valid KYC document path and Supabase connection are required.');
  }
  const { data, error } = await supabase.storage
    .from('seller-kyc-documents')
    .createSignedUrl(objectPath, 300);
  if (error || !data?.signedUrl) {
    throw new Error(error?.message || 'Unable to generate temporary KYC access link.');
  }
  return data.signedUrl;
}

export async function registerSeller(
  sellerData: Omit<Seller, 'id' | 'status' | 'commissionRate' | 'rating' | 'createdAt'>
): Promise<Seller> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const ownerId = globalState.currentUser?.id;
  if (!supabase || !ownerId || !isUuid(ownerId)) {
    throw new Error('Please connect Supabase and sign in before registering a seller account.');
  }
  const shopUuid = generateUuid();
  const newSeller: Seller = {
    ...sellerData,
    id: shopUuid,
    userId: ownerId,
    status: 'pending',
    commissionRate: 10,
    rating: 0,
    createdAt: new Date().toISOString(),
  };

  const { error } = await supabase.from('seller_shops').insert({
    id: shopUuid,
    owner_id: ownerId,
    shop_name: newSeller.storeName,
    owner_name: newSeller.ownerName,
    phone: newSeller.phone,
    email: newSeller.email,
    city: newSeller.city,
    state: newSeller.state,
    pincode: newSeller.pincode,
    pickup_address: newSeller.pickupAddress,
    upi_id: newSeller.upiId || null,
    bank_account: newSeller.bankAccount || null,
    ifsc_code: newSeller.ifscCode || null,
    kyc_document_path: newSeller.kycDocumentPath || null,
    approval_status: 'pending',
    rating: 0,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while submitting seller application.');
  }
  if (error) throw new Error(`Seller application was not saved: ${error.message}`);

  globalState.sellers.push(newSeller);
  notify();
  return newSeller;
}

export async function setSellerStatus(sellerId: string, nextStatus: SellerStatus): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin') {
    throw new Error('Admin authentication and Supabase connection are required.');
  }
  const { data, error } = await supabase
    .from('seller_shops')
    .update({ approval_status: nextStatus })
    .eq('id', sellerId)
    .select('id');
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while updating seller status.');
  }
  if (error) throw new Error(`Seller status update failed: ${error.message}`);
  if (!data || data.length === 0) throw new Error('Seller status was not updated. Check admin permissions.');
  const seller = globalState.sellers.find((item) => item.id === sellerId);
  if (seller) seller.status = nextStatus;
  notify();
  void syncSupabase();
}

export const approveSeller = (sellerId: string) => setSellerStatus(sellerId, 'approved');
export const rejectSeller = (sellerId: string) => setSellerStatus(sellerId, 'rejected');
export const suspendSeller = (sellerId: string) => setSellerStatus(sellerId, 'suspended');

export async function updateSellerCommission(sellerId: string, commissionRate: number): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin') {
    throw new Error('Admin authentication and Supabase connection are required.');
  }
  if (Number.isNaN(commissionRate) || commissionRate < 0 || commissionRate > 100) {
    throw new Error('Commission rate must be between 0% and 100%.');
  }
  const { data, error } = await supabase
    .from('seller_shops')
    .update({ commission_rate: commissionRate })
    .eq('id', sellerId)
    .select('id');
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while updating seller commission.');
  }
  if (error) throw new Error(`Commission update failed: ${error.message}`);
  if (!data || data.length === 0) throw new Error('Commission rate was not updated.');
  const seller = globalState.sellers.find((s) => s.id === sellerId);
  if (seller) seller.commissionRate = commissionRate;
  notify();
  void syncSupabase();
}

export async function addProduct(
  productData: Omit<Product, 'id' | 'rating' | 'ratingCount' | 'createdAt'>
): Promise<Product> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const ownedApprovedShop = globalState.sellers.find(
    (seller) =>
      seller.userId === globalState.currentUser?.id &&
      seller.status === 'approved' &&
      !seller.isArchived
  );
  if (!ownedApprovedShop) {
    const archivedShop = globalState.sellers.find(
      (seller) =>
        seller.userId === globalState.currentUser?.id &&
        seller.status === 'approved' &&
        Boolean(seller.isArchived)
    );
    if (archivedShop) {
      throw new Error('Archived seller shops cannot add new product listings.');
    }
  }
  if (!supabase || !globalState.currentUser?.id || !ownedApprovedShop) {
    throw new Error('An approved seller account and active Supabase connection are required to list products.');
  }
  if (productData.sellerId !== ownedApprovedShop.id) {
    throw new Error('You can only add products to your own approved seller shop.');
  }
  if (productData.price <= 0 || productData.mrp < productData.price || productData.stock < 0) {
    throw new Error('Check product price, MRP and stock values.');
  }

  const productUuid = generateUuid();
  const discount =
    productData.mrp > productData.price
      ? Math.round(((productData.mrp - productData.price) / productData.mrp) * 100)
      : 0;
  const newProduct: Product = {
    ...productData,
    id: productUuid,
    rating: 0,
    ratingCount: 0,
    createdAt: new Date().toISOString(),
  };

  const { error } = await supabase.from('products').insert({
    id: productUuid,
    seller_shop_id: ownedApprovedShop.id,
    product_name: newProduct.title,
    category: newProduct.category,
    image_url: newProduct.imageUrl,
    description: newProduct.description,
    price_inr: newProduct.price,
    mrp: newProduct.mrp,
    discount_percent: discount,
    rating: 0,
    rating_count: 0,
    stock_quantity: newProduct.stock,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while saving product.');
  }
  if (error) throw new Error(`Product was not saved: ${error.message}`);

  globalState.products.unshift(newProduct);
  globalState.categories = recomputeCategoryCounts(globalState.categories, globalState.products);
  notify();
  return newProduct;
}

export async function updateProduct(
  productId: string,
  updates: {
    title: string;
    description: string;
    category: string;
    price: number;
    mrp: number;
    stock: number;
    imageUrl: string;
  }
): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || !isUuid(productId)) {
    throw new Error('Valid product and Supabase connection are required.');
  }
  const existingProd = globalState.products.find((p) => p.id === productId);
  const isAdmin = globalState.currentUser?.role === 'admin';
  if (!isAdmin) {
    const ownerShop = globalState.sellers.find(
      (s) =>
        s.id === existingProd?.sellerId &&
        s.userId === globalState.currentUser?.id &&
        s.status === 'approved'
    );
    if (!ownerShop) {
      throw new Error('Only the approved owning seller shop can update this listing.');
    }
    if (ownerShop.isArchived) {
      throw new Error('Archived seller shops cannot modify product listings.');
    }
  }
  if (updates.price <= 0 || updates.mrp < updates.price || updates.stock < 0) {
    throw new Error('Check product price, MRP (>= price), and stock (>= 0).');
  }
  const discount =
    updates.mrp > updates.price
      ? Math.round(((updates.mrp - updates.price) / updates.mrp) * 100)
      : 0;

  const { data, error } = await supabase
    .from('products')
    .update({
      product_name: updates.title.trim(),
      description: updates.description.trim(),
      category: updates.category,
      price_inr: updates.price,
      mrp: updates.mrp,
      discount_percent: discount,
      stock_quantity: updates.stock,
      image_url: updates.imageUrl.trim(),
    })
    .eq('id', productId)
    .select('id');

  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while updating product.');
  }
  if (error) throw new Error(`Product update failed: ${error.message}`);
  if (!data || data.length === 0) throw new Error('Product was not updated. Check shop approval & ownership.');

  globalState.products = globalState.products.map((p) =>
    p.id === productId
      ? {
          ...p,
          title: updates.title.trim(),
          description: updates.description.trim(),
          category: updates.category,
          price: updates.price,
          mrp: updates.mrp,
          stock: updates.stock,
          imageUrl: updates.imageUrl.trim(),
        }
      : p
  );
  globalState.categories = recomputeCategoryCounts(globalState.categories, globalState.products);
  notify();
}

export async function moderateProduct(
  productId: string,
  moderation: { badge?: string | null; isFeatured?: boolean }
): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin' || !isUuid(productId)) {
    throw new Error('Admin authentication and valid product ID are required.');
  }
  const { data, error } = await supabase
    .from('products')
    .update({
      badge: moderation.badge === undefined ? undefined : moderation.badge || null,
      is_featured: moderation.isFeatured,
    })
    .eq('id', productId)
    .select('id');
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while moderating product.');
  }
  if (error) throw new Error(`Moderation update failed: ${error.message}`);
  if (!data || data.length === 0) throw new Error('Product moderation was not saved.');

  globalState.products = globalState.products.map((p) =>
    p.id === productId
      ? {
          ...p,
          badge: moderation.badge === undefined ? p.badge : moderation.badge || undefined,
          isFeatured: moderation.isFeatured === undefined ? p.isFeatured : moderation.isFeatured,
        }
      : p
  );
  notify();
  void syncSupabase();
}

export async function archiveProduct(productId: string, archived = true): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || !isUuid(productId)) {
    throw new Error('A connected database and valid product record are required to archive a listing.');
  }
  const isAdmin = globalState.currentUser?.role === 'admin';
  const targetProduct = globalState.products.find((p) => p.id === productId);
  if (!isAdmin) {
    const ownerShop = globalState.sellers.find(
      (s) =>
        s.id === targetProduct?.sellerId &&
        s.userId === globalState.currentUser?.id &&
        s.status === 'approved'
    );
    if (!ownerShop) {
      throw new Error('Only the approved owning seller shop can archive or restore this listing.');
    }
    if (ownerShop.isArchived) {
      throw new Error('Archived seller shops cannot modify product archive state.');
    }
    if (!archived && targetProduct?.isArchivedByAdmin) {
      throw new Error('This product was archived by a SARVEX administrator and can only be restored by an administrator.');
    }
  }

  const archivedAt = archived ? new Date().toISOString() : null;
  const { data, error } = await supabase
    .from('products')
    .update({ is_archived: archived, archived_at: archivedAt })
    .eq('id', productId)
    .select('id');
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while archiving product.');
  }
  if (error) throw new Error(`Product archive failed: ${error.message}`);
  if (!data || data.length === 0) throw new Error('Product was not updated. Check seller ownership and permissions.');

  globalState.products = globalState.products.map((product) =>
    product.id === productId
      ? {
          ...product,
          isArchived: archived,
          isArchivedByAdmin: archived ? (isAdmin ? true : product.isArchivedByAdmin) : false,
          archivedAt: archivedAt || undefined,
        }
      : product
  );
  if (archived) {
    globalState.cart = globalState.cart.filter((item) => item.product.id !== productId);
  }
  globalState.categories = recomputeCategoryCounts(globalState.categories, globalState.products);
  notify();
  void syncSupabase();
}

export async function archiveSellerShop(sellerId: string, archived = true): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const ownerId = globalState.currentUser?.id;
  if (!supabase || !ownerId || !isUuid(ownerId) || !isUuid(sellerId)) {
    throw new Error('A connected database, authenticated user, and valid seller shop ID are required.');
  }
  const isAdmin = globalState.currentUser?.role === 'admin';
  const targetShop = globalState.sellers.find((s) => s.id === sellerId);
  if (!isAdmin && targetShop?.userId !== ownerId) {
    throw new Error('Only the owning merchant or an administrator can archive or restore this seller shop.');
  }
  const archivedAt = archived ? new Date().toISOString() : null;
  const { data, error } = await supabase
    .from('seller_shops')
    .update({ is_archived: archived, archived_at: archivedAt })
    .eq('id', sellerId)
    .select('id');
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while archiving seller shop.');
  }
  if (error) throw new Error(`Seller shop archive failed: ${error.message}`);
  if (!data || data.length === 0) throw new Error('Seller shop was not updated. Check ownership or admin permissions.');

  globalState.sellers = globalState.sellers.map((s) =>
    s.id === sellerId ? { ...s, isArchived: archived, archivedAt: archivedAt || undefined } : s
  );
  notify();
  void syncSupabase();
}

export async function saveCategory(cat: {
  id?: string;
  name: string;
  slug: string;
  iconName: string;
  imageUrl: string;
}): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin') {
    throw new Error('Admin authentication is required.');
  }
  const cleanSlug = cat.slug
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, '-');
  if (!cat.name.trim() || !cleanSlug) {
    throw new Error('Category name and slug are required.');
  }
  const catId = cat.id?.trim() || `cat-${cleanSlug}`;
  const { error } = await supabase.from('categories').upsert(
    {
      id: catId,
      name: cat.name.trim(),
      slug: cleanSlug,
      icon: cat.iconName || 'LayoutGrid',
      image_url: cat.imageUrl.trim() || null,
      item_count: globalState.products.filter((p) => p.category === cleanSlug).length,
    },
    { onConflict: 'id' }
  );
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while saving category.');
  }
  if (error) throw new Error(`Category save failed: ${error.message}`);
  await syncSupabase();
}

export async function deleteCategory(categoryId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin') {
    throw new Error('Admin authentication is required.');
  }
  const { error } = await supabase.from('categories').delete().eq('id', categoryId);
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while deleting category.');
  }
  if (error) throw new Error(`Category delete failed: ${error.message}`);
  await syncSupabase();
}

export async function saveBanner(banner: {
  id?: string;
  tag: string;
  title: string;
  subtitle: string;
  featureText?: string;
  ctaText: string;
  ctaAction: BannerCtaAction;
  ctaCategory?: string;
  theme: BannerTheme;
  sortOrder: number;
  isActive: boolean;
}): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin') {
    throw new Error('Admin authentication is required.');
  }
  const bannerId = banner.id && isUuid(banner.id) ? banner.id : generateUuid();
  const { error } = await supabase.from('banners').upsert(
    {
      id: bannerId,
      tag: banner.tag.trim(),
      title: banner.title.trim(),
      subtitle: banner.subtitle.trim(),
      feature_text: banner.featureText?.trim() || null,
      cta_text: banner.ctaText.trim() || 'Explore',
      cta_action: banner.ctaAction,
      cta_category: banner.ctaCategory?.trim() || null,
      theme: banner.theme,
      sort_order: Number(banner.sortOrder || 0),
      is_active: banner.isActive,
    },
    { onConflict: 'id' }
  );
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while saving banner.');
  }
  if (error) throw new Error(`Banner save failed: ${error.message}`);
  await syncSupabase();
}

export async function deleteBanner(bannerId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin' || !isUuid(bannerId)) {
    throw new Error('Admin authentication is required.');
  }
  const { error } = await supabase.from('banners').delete().eq('id', bannerId);
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while deleting banner.');
  }
  if (error) throw new Error(`Banner delete failed: ${error.message}`);
  await syncSupabase();
}

export async function recordSellerPayout(payout: {
  sellerShopId: string;
  grossAmount: number;
  commissionAmount: number;
  payoutStatus: PayoutStatus;
  referenceNote?: string;
}): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin') {
    throw new Error('Admin authentication is required.');
  }
  const netPayable = Math.max(0, Number((payout.grossAmount - payout.commissionAmount).toFixed(2)));
  const { error } = await supabase.from('seller_payouts').insert({
    id: generateUuid(),
    seller_shop_id: payout.sellerShopId,
    gross_amount: payout.grossAmount,
    commission_amount: payout.commissionAmount,
    net_payable: netPayable,
    payout_status: payout.payoutStatus,
    reference_note: payout.referenceNote?.trim() || null,
    settled_at: payout.payoutStatus === 'settled' ? new Date().toISOString() : null,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while recording payout.');
  }
  if (error) throw new Error(`Payout record failed: ${error.message}`);
  await syncSupabase();
}

export async function updatePayoutStatus(payoutId: string, payoutStatus: PayoutStatus): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || globalState.currentUser?.role !== 'admin' || !isUuid(payoutId)) {
    throw new Error('Admin authentication is required.');
  }
  const { error } = await supabase
    .from('seller_payouts')
    .update({
      payout_status: payoutStatus,
      settled_at: payoutStatus === 'settled' ? new Date().toISOString() : null,
    })
    .eq('id', payoutId);
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while updating payout status.');
  }
  if (error) throw new Error(`Payout status update failed: ${error.message}`);
  await syncSupabase();
}

export async function addReview(
  productId: string,
  reviewData: {
    customerName: string;
    customerCity?: string;
    rating: number;
    title: string;
    comment: string;
  }
): Promise<Review> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  const customerId = globalState.currentUser?.id;
  if (!supabase || !customerId || !isUuid(customerId) || !isUuid(productId)) {
    throw new Error('Sign in and connect Supabase before submitting a review.');
  }
  if (!Number.isInteger(reviewData.rating) || reviewData.rating < 1 || reviewData.rating > 5) {
    throw new Error('Review rating must be between 1 and 5.');
  }
  const { data, error } = await supabase
    .from('reviews')
    .insert({
      id: generateUuid(),
      product_id: productId,
      customer_id: customerId,
      customer_name: reviewData.customerName.trim(),
      customer_city: reviewData.customerCity?.trim() || null,
      rating: reviewData.rating,
      title: reviewData.title.trim(),
      comment: reviewData.comment.trim(),
      is_verified_buyer: false,
      helpful_count: 0,
    })
    .select('*')
    .single();
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while submitting review.');
  }
  if (error) throw new Error(`Review was not saved: ${error.message}`);
  if (!data) throw new Error('The database did not confirm the review.');

  const savedReview: Review = {
    id: data.id,
    productId: data.product_id,
    customerName: data.customer_name,
    customerCity: data.customer_city || '',
    rating: Number(data.rating),
    title: data.title,
    comment: data.comment,
    isVerifiedBuyer: Boolean(data.is_verified_buyer),
    createdAt: data.created_at,
    helpfulCount: Number(data.helpful_count || 0),
  };
  globalState.reviews.unshift(savedReview);
  notify();
  void syncSupabase();
  return savedReview;
}

export async function markReviewHelpful(reviewId: string): Promise<void> {
  assertMarketplaceWritesEnabled();
  const capturedSessionEpoch = sessionEpoch;
  const capturedInvalidationEpoch = authInvalidationEpoch;
  const supabase = resolveSupabase();
  if (!supabase || !isUuid(reviewId) || !globalState.currentUser) {
    throw new Error('Sign in and connect Supabase before voting on a review.');
  }
  const { data: newCount, error } = await supabase.rpc('vote_review_helpful', {
    p_review_id: reviewId,
  });
  if (!isEpochValid(capturedSessionEpoch, capturedInvalidationEpoch)) {
    throw new Error('Session changed while voting on review.');
  }
  if (error) throw new Error(`Helpful vote was not saved: ${error.message}`);
  if (typeof newCount !== 'number') throw new Error('The database did not confirm the helpful vote.');
  const review = globalState.reviews.find((item) => item.id === reviewId);
  if (review) review.helpfulCount = newCount;
  notify();
}

// Test & verification helpers (read-only snapshot + isolated test reset)
export function getMarketplaceStoreSnapshot(): Readonly<MarketplaceState> & {
  sessionEpoch: number;
  authInvalidationEpoch: number;
  syncGeneration: number;
  hasActiveAuthListener: boolean;
  configListenerAttached: boolean;
  inMemoryIdempotencyCount: number;
} {
  return {
    ...globalState,
    sessionEpoch,
    authInvalidationEpoch,
    syncGeneration,
    hasActiveAuthListener: unsubscribeAuthSubscription !== null,
    configListenerAttached: configChangeListenerAttached,
    inMemoryIdempotencyCount: checkoutIdempotencyKeys.size,
  };
}

export function __configureMarketplaceStoreForTests(options: {
  supabaseProvider?: (() => SupabaseClientLike | null) | null;
  resetState?: boolean;
}): void {
  if ('supabaseProvider' in options) {
    customSupabaseProvider = options.supabaseProvider ?? null;
  }
  if (options.resetState) {
    teardownMarketplaceStoreListeners();
    invalidateAuthEpoch();
    syncInFlight = null;
    globalState = loadInitialState();
    clearCheckoutIdempotencyKey();
    listeners.clear();
  }
}

export function useMarketplace() {
  const [state, setState] = useState<MarketplaceState>(globalState);

  useEffect(() => {
    const listener = () => setState({ ...globalState });
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  }, []);

  useEffect(() => {
    mountedHookConsumers += 1;
    const isFirstConsumer = mountedHookConsumers === 1;
    ensureMarketplaceStoreListeners();
    if (isFirstConsumer) {
      void syncSupabase();
    }

    return () => {
      mountedHookConsumers = Math.max(0, mountedHookConsumers - 1);
      if (mountedHookConsumers === 0) {
        teardownMarketplaceStoreListeners();
      }
    };
  }, []);

  // Filtered buyer views (hide archived listings and products from archived shops from public catalog)
  const filteredProducts = globalState.products.filter((p) => {
    const productShop = globalState.sellers.find((s) => s.id === p.sellerId);
    if (p.isArchived || productShop?.isArchived) return false;
    const q = globalState.searchQuery.toLowerCase();
    const matchesSearch =
      !q ||
      p.title.toLowerCase().includes(q) ||
      p.description.toLowerCase().includes(q) ||
      p.category.toLowerCase().includes(q) ||
      p.sellerName.toLowerCase().includes(q);

    const matchesCategory =
      !globalState.selectedCategory || p.category === globalState.selectedCategory;

    return matchesSearch && matchesCategory;
  });

  const cartTotalAmount = globalState.cart.reduce(
    (acc, item) => acc + item.product.price * item.quantity,
    0
  );

  const cartTotalMrp = globalState.cart.reduce(
    (acc, item) => acc + item.product.mrp * item.quantity,
    0
  );

  const cartTotalSavings = cartTotalMrp - cartTotalAmount;

  const currentSeller = globalState.sellers.find(
    (s) => s.userId === globalState.currentUser?.id
  );

  const stats = {
    gmv: globalState.orders.reduce(
      (sum, o) => sum + (o.status !== 'cancelled' ? (o.activeTotalAmount ?? o.totalAmount) : 0),
      0
    ),
    totalOrders: globalState.orders.length,
    totalSellers: globalState.sellers.filter((s) => !s.isArchived).length,
    activeProducts: globalState.products.filter((p) => !p.isArchived).length,
    pendingApprovals: globalState.sellers.filter((s) => !s.isArchived && s.status === 'pending').length,
  };

  return {
    ...state,
    isSupabaseConnected: Boolean(resolveSupabase()),
    filteredProducts,
    cartTotalAmount,
    cartTotalMrp,
    cartTotalSavings,
    currentSeller,
    stats,
    refreshMarketplace: () => syncSupabase(),
    refreshCurrentUserRole,
    clearRoleNotice,
    setActiveRole,
    loginUserWithSupabase,
    logoutUser,
    updateCustomerProfile,
    saveCustomerAddress,
    deleteCustomerAddress,
    setSearchQuery,
    setSelectedCategory,
    addToCart,
    updateCartQuantity,
    removeFromCart,
    clearCart,
    toggleWishlist,
    placeOrder,
    cancelOrder,
    cancelOrderItem,
    updateOrderItemsStatus,
    updateOrderStatus,
    uploadProductImage,
    uploadKycDocument,
    getKycDocumentSignedUrl,
    registerSeller,
    approveSeller,
    rejectSeller,
    suspendSeller,
    updateSellerCommission,
    addProduct,
    updateProduct,
    moderateProduct,
    archiveProduct,
    archiveSellerShop,
    saveCategory,
    deleteCategory,
    saveBanner,
    deleteBanner,
    recordSellerPayout,
    updatePayoutStatus,
    addReview,
    markReviewHelpful,
  };
}

export type UserRole = 'customer' | 'seller' | 'admin';

export interface UserProfile {
  id: string;
  email: string;
  fullName: string;
  phone: string;
  role: UserRole;
  city?: string;
  state?: string;
  pincode?: string;
  address?: string;
  avatarUrl?: string;
  createdAt: string;
}

export interface CustomerAddress {
  id: string;
  ownerId: string;
  label: string;
  fullName: string;
  phone: string;
  addressLine: string;
  city: string;
  state: string;
  pincode: string;
  isDefault: boolean;
  createdAt: string;
}

export type SellerStatus = 'pending' | 'approved' | 'rejected' | 'suspended';

export interface Seller {
  id: string;
  userId: string;
  storeName: string;
  ownerName: string;
  phone: string;
  email: string;
  city: string;
  state: string;
  pincode: string;
  pickupAddress: string;
  upiId?: string;
  bankAccount?: string;
  ifscCode?: string;
  kycDocumentPath?: string;
  status: SellerStatus;
  commissionRate: number;
  rating: number;
  isArchived?: boolean;
  archivedAt?: string;
  createdAt: string;
}

export interface Category {
  id: string;
  name: string;
  slug: string;
  iconName: string;
  imageUrl: string;
  itemCount: number;
}

export type BannerTheme = 'blue' | 'orange' | 'dark' | 'emerald';
export type BannerCtaAction = 'explore' | 'register_seller' | 'category';

export interface MarketplaceBanner {
  id: string;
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
  createdAt: string;
}

export interface Product {
  id: string;
  sellerId: string;
  sellerName: string;
  title: string;
  description: string;
  category: string;
  price: number; // Current selling price in INR (₹)
  mrp: number; // Original Maximum Retail Price in INR (₹)
  stock: number;
  imageUrl: string;
  badge?: string; // e.g. "SARVEX Assured", "Bestseller", "Deal of the Day"
  rating: number;
  ratingCount: number;
  isCodAvailable: boolean;
  isFeatured?: boolean;
  isArchived?: boolean;
  isArchivedByAdmin?: boolean;
  archivedAt?: string;
  createdAt: string;
}

export interface Review {
  id: string;
  productId: string;
  customerName: string;
  customerCity?: string;
  rating: number; // 1 to 5
  title: string;
  comment: string;
  isVerifiedBuyer: boolean;
  createdAt: string;
  helpfulCount: number;
}

export interface CartItem {
  product: Product;
  quantity: number;
}

export type OrderStatus =
  | 'placed'
  | 'confirmed'
  | 'packed'
  | 'shipped'
  | 'out_for_delivery'
  | 'delivered'
  | 'cancelled';

export interface OrderItem {
  id: string;
  productId: string;
  sellerId: string;
  title: string;
  price: number;
  quantity: number;
  imageUrl: string;
  itemStatus?: OrderStatus;
  commissionRate?: number;
  commissionAmount?: number;
  sellerPayableAmount?: number;
}

export interface Order {
  id: string; // Human-readable order code shown to customers
  databaseId?: string; // Supabase UUID used for database updates
  customerId: string;
  customerName: string;
  customerPhone: string;
  customerEmail?: string;
  shippingAddress: string;
  city: string;
  state: string;
  pincode: string;
  items: OrderItem[];
  totalAmount: number;
  activeTotalAmount?: number;
  cancelledAmount?: number;
  financialReconciliationStatus?: 'reconciled' | 'quarantined_legacy_mismatch';
  paymentMethod: 'cod';
  status: OrderStatus;
  statusHistory: {
    status: OrderStatus;
    timestamp: string;
    note: string;
  }[];
  createdAt: string;
}

export type PayoutStatus = 'pending' | 'processing' | 'settled' | 'failed';

export interface SellerPayout {
  id: string;
  sellerShopId: string;
  grossAmount: number;
  commissionAmount: number;
  netPayable: number;
  payoutStatus: PayoutStatus;
  referenceNote?: string;
  settledAt?: string;
  createdAt: string;
}

export interface AdminAuditLog {
  id: string;
  actorId?: string;
  actorRole?: string;
  action: string;
  targetTable: string;
  targetId?: string;
  details: Record<string, unknown>;
  createdAt: string;
}

export interface CustomerSummary {
  id: string;
  ownerId: string;
  displayName: string;
  email: string;
  phone: string;
  city: string;
  state: string;
  pincode: string;
  accountRole: UserRole;
  createdAt: string;
}

export interface MarketplaceStats {
  gmv: number;
  totalOrders: number;
  totalSellers: number;
  activeProducts: number;
  pendingApprovals: number;
}

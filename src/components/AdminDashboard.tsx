import React, { useState } from 'react';
import {
  ShieldCheck,
  Store,
  Package,
  CheckCircle2,
  XCircle,
  Clock,
  Database,
  Eye,
  Ban,
  Percent,
  Layers,
  Image as ImageIcon,
  Wallet,
  Users,
  History,
  Trash2,
  Archive,
  RotateCcw,
  Plus,
  Edit3,
  FileText,
  X,
  AlertCircle,
  Loader2,
  Lock
} from 'lucide-react';
import { useMarketplace } from '../lib/marketplaceStore';
import {
  OrderStatus,
  Order,
  BannerTheme,
  BannerCtaAction,
  PayoutStatus
} from '../types/marketplace';
import { getStoredSupabaseConfig } from '../lib/supabaseClient';
import { DatabaseSettingsCard } from './DatabaseSettingsCard';

interface AdminDashboardProps {
  onOpenSupabaseModal: () => void;
  onViewOrder: (order: Order) => void;
}

type AdminTab = 'sellers' | 'catalog' | 'banners' | 'orders' | 'payouts' | 'audit';

export const AdminDashboard: React.FC<AdminDashboardProps> = ({
  onOpenSupabaseModal,
  onViewOrder,
}) => {
  const {
    sellers,
    orders,
    products,
    categories,
    banners,
    sellerPayouts,
    customerDirectory,
    auditLogs,
    stats,
    marketplaceWritesEnabled,
    approveSeller,
    rejectSeller,
    suspendSeller,
    updateSellerCommission,
    getKycDocumentSignedUrl,
    moderateProduct,
    archiveProduct,
    archiveSellerShop,
    saveCategory,
    deleteCategory,
    saveBanner,
    deleteBanner,
    updateOrderStatus,
    cancelOrder,
    recordSellerPayout,
    updatePayoutStatus,
  } = useMarketplace();

  const [adminTab, setAdminTab] = useState<AdminTab>('sellers');
  const [orderFilter, setOrderFilter] = useState<OrderStatus | 'all'>('all');
  const [notice, setNotice] = useState('');
  const [errorMsg, setErrorMsg] = useState('');
  const [busyKey, setBusyKey] = useState<string | null>(null);

  // Seller commission editor map
  const [commissionInputs, setCommissionInputs] = useState<Record<string, string>>({});

  // KYC Preview modal
  const [kycPreviewUrl, setKycPreviewUrl] = useState<string | null>(null);

  // Category editor state
  const [catId, setCatId] = useState<string | undefined>(undefined);
  const [catName, setCatName] = useState('');
  const [catSlug, setCatSlug] = useState('');
  const [catIcon, setCatIcon] = useState('LayoutGrid');
  const [catImageUrl, setCatImageUrl] = useState('');

  // Banner editor state
  const [bannerId, setBannerId] = useState<string | undefined>(undefined);
  const [bannerTag, setBannerTag] = useState('FESTIVE OFFER');
  const [bannerTitle, setBannerTitle] = useState('');
  const [bannerSubtitle, setBannerSubtitle] = useState('');
  const [bannerFeature, setBannerFeature] = useState('');
  const [bannerCtaText, setBannerCtaText] = useState('Explore');
  const [bannerCtaAction, setBannerCtaAction] = useState<BannerCtaAction>('explore');
  const [bannerCtaCategory, setBannerCtaCategory] = useState('');
  const [bannerTheme, setBannerTheme] = useState<BannerTheme>('blue');
  const [bannerSortOrder, setBannerSortOrder] = useState<number>(1);
  const [bannerIsActive, setBannerIsActive] = useState(true);

  // Payout reference note input per shop
  const [payoutNotes, setPayoutNotes] = useState<Record<string, string>>({});

  const { isConfigured: isSupabaseConnected } = getStoredSupabaseConfig();

  const pendingSellers = sellers.filter((s) => s.status === 'pending');
  const reviewedSellers = sellers.filter((s) => s.status !== 'pending');
  const filteredOrders = orders.filter((o) =>
    orderFilter === 'all' ? true : o.status === orderFilter
  );

  const runAdminAction = async (key: string, fn: () => Promise<void>, successText: string) => {
    setErrorMsg('');
    setNotice('');
    setBusyKey(key);
    try {
      await fn();
      setNotice(successText);
      setTimeout(() => setNotice(''), 3500);
    } catch (err: any) {
      setErrorMsg(err?.message || 'Admin action failed.');
    } finally {
      setBusyKey(null);
    }
  };

  const handleViewKyc = async (sellerId: string, path: string) => {
    setErrorMsg('');
    setBusyKey(`kyc-${sellerId}`);
    try {
      const signed = await getKycDocumentSignedUrl(path);
      setKycPreviewUrl(signed);
    } catch (err: any) {
      setErrorMsg(err?.message || 'Unable to generate temporary KYC document link.');
    } finally {
      setBusyKey(null);
    }
  };

  // Compute real seller delivered financials from synced orders (per delivered item for partial-cancel accuracy)
  const sellerFinancialSummaries = sellers
    .filter((s) => s.status === 'approved' || s.status === 'suspended')
    .map((seller) => {
      let deliveredGross = 0;
      let deliveredCommission = 0;
      let deliveredNet = 0;
      for (const order of orders) {
        for (const item of order.items) {
          if (item.sellerId !== seller.id) continue;
          const st = item.itemStatus || order.status || 'placed';
          if (st !== 'delivered') continue;
          const g = item.price * item.quantity;
          const rate = item.commissionRate ?? seller.commissionRate;
          const c = item.commissionAmount ?? Number(((g * rate) / 100).toFixed(2));
          const n = item.sellerPayableAmount ?? Number((g - c).toFixed(2));
          deliveredGross += g;
          deliveredCommission += c;
          deliveredNet += n;
        }
      }
      const recordedTotal = sellerPayouts
        .filter((p) => p.sellerShopId === seller.id && p.payoutStatus !== 'failed')
        .reduce((sum, p) => sum + p.netPayable, 0);
      const pendingSettlement = Math.max(0, Number((deliveredNet - recordedTotal).toFixed(2)));
      return {
        seller,
        deliveredGross: Number(deliveredGross.toFixed(2)),
        deliveredCommission: Number(deliveredCommission.toFixed(2)),
        deliveredNet: Number(deliveredNet.toFixed(2)),
        recordedTotal: Number(recordedTotal.toFixed(2)),
        pendingSettlement,
      };
    });

  const deliveredGmv = orders.reduce(
    (sum, o) =>
      sum +
      o.items
        .filter((i) => (i.itemStatus || o.status) === 'delivered')
        .reduce((s, i) => s + i.price * i.quantity, 0),
    0
  );

  return (
    <div className="pb-24 max-w-screen-md mx-auto p-3 space-y-4">
      {/* Header */}
      <div className="bg-[#1e3a8a] text-white p-4 rounded-2xl shadow-md">
        <div className="flex items-center justify-between gap-2">
          <div className="flex items-center gap-2">
            <div className="p-2 bg-[#f97316] rounded-xl text-white">
              <ShieldCheck size={22} />
            </div>
            <div>
              <h1 className="text-base sm:text-lg font-black tracking-tight">
                SARVEX Central Admin
              </h1>
              <p className="text-xs text-blue-200">
                Governance • KYC • Catalog • Payouts • Audit Logs
              </p>
            </div>
          </div>

          <button
            onClick={onOpenSupabaseModal}
            className={`flex items-center gap-1.5 px-2.5 py-1.5 rounded-lg text-[11px] font-bold border transition ${
              isSupabaseConnected
                ? 'bg-emerald-900/80 text-emerald-300 border-emerald-400/50'
                : 'bg-amber-900/80 text-amber-300 border-amber-400/50'
            }`}
          >
            <Database size={13} />
            <span>{isSupabaseConnected ? 'DB Connected' : 'Setup DB'}</span>
          </button>
        </div>

        {/* 4 KPI Cards */}
        <div className="grid grid-cols-2 sm:grid-cols-4 gap-2 mt-4">
          <div className="bg-blue-900/60 p-2.5 rounded-xl border border-blue-700/50">
            <span className="text-[10px] text-blue-200 uppercase font-bold block">Active GMV</span>
            <p className="text-base font-black text-white">₹{stats.gmv.toLocaleString('en-IN')}</p>
            <span className="text-[9px] text-emerald-300 font-medium">
              Delivered: ₹{deliveredGmv.toLocaleString('en-IN')}
            </span>
          </div>

          <div className="bg-blue-900/60 p-2.5 rounded-xl border border-blue-700/50">
            <span className="text-[10px] text-blue-200 uppercase font-bold block">Total Orders</span>
            <p className="text-base font-black text-white">{stats.totalOrders}</p>
            <span className="text-[9px] text-blue-200 font-medium">Cash on Delivery</span>
          </div>

          <div className="bg-blue-900/60 p-2.5 rounded-xl border border-blue-700/50">
            <span className="text-[10px] text-blue-200 uppercase font-bold block">Sellers</span>
            <p className="text-base font-black text-white">{stats.totalSellers}</p>
            <span className="text-[9px] text-amber-300 font-medium">
              {pendingSellers.length} Pending KYC
            </span>
          </div>

          <div className="bg-blue-900/60 p-2.5 rounded-xl border border-blue-700/50">
            <span className="text-[10px] text-blue-200 uppercase font-bold block">Products</span>
            <p className="text-base font-black text-white">{stats.activeProducts}</p>
            <span className="text-[9px] text-emerald-300 font-medium">
              {categories.length} Categories
            </span>
          </div>
        </div>
      </div>

      {/* Sub-navigation Tabs */}
      <div className="flex items-center gap-1 overflow-x-auto no-scrollbar bg-white p-1.5 rounded-xl border border-gray-200 shadow-xs">
        {[
          { id: 'sellers', label: `Sellers (${pendingSellers.length})`, icon: Store },
          { id: 'catalog', label: 'Catalog', icon: Layers },
          { id: 'banners', label: 'Banners', icon: ImageIcon },
          { id: 'orders', label: 'Orders', icon: Package },
          { id: 'payouts', label: 'Payouts', icon: Wallet },
          { id: 'audit', label: 'Users & Audit', icon: History },
        ].map(({ id, label, icon: Icon }) => (
          <button
            key={id}
            onClick={() => setAdminTab(id as AdminTab)}
            className={`px-3 py-1.5 rounded-lg text-[11px] font-bold whitespace-nowrap flex items-center gap-1.5 transition ${
              adminTab === id
                ? 'bg-[#1e3a8a] text-white shadow-xs'
                : 'text-gray-600 hover:bg-gray-100'
            }`}
          >
            <Icon size={13} />
            <span>{label}</span>
          </button>
        ))}
      </div>

      {!marketplaceWritesEnabled && (
        <div className="p-3 bg-amber-50 border border-amber-200 text-amber-900 text-xs rounded-xl font-semibold flex items-center gap-2">
          <Lock size={15} className="shrink-0" />
          <span>Marketplace writes are currently frozen pending V4.1 verification. Admin write actions are disabled.</span>
        </div>
      )}

      {errorMsg && (
        <div className="p-3 bg-red-50 border border-red-200 text-red-800 text-xs rounded-xl font-bold flex items-start gap-2" role="alert">
          <AlertCircle size={15} className="shrink-0 mt-0.5" />
          <span>{errorMsg}</span>
        </div>
      )}
      {notice && (
        <div className="p-3 bg-emerald-50 border border-emerald-200 text-emerald-800 text-xs rounded-xl font-bold flex items-center gap-2">
          <CheckCircle2 size={15} className="shrink-0" />
          <span>{notice}</span>
        </div>
      )}

      {/* TAB 1: SELLERS & KYC */}
      {adminTab === 'sellers' && (
        <div className="space-y-4">
          <DatabaseSettingsCard />

          {/* Pending Seller Approval Queue */}
          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
            <div className="flex items-center justify-between">
              <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
                <Clock size={15} className="text-[#f97316]" /> Pending Seller Queue ({pendingSellers.length})
              </h3>
            </div>

            {pendingSellers.length === 0 ? (
              <div className="p-3.5 bg-emerald-50 rounded-lg text-emerald-800 text-xs font-medium flex items-center gap-2">
                <CheckCircle2 size={16} className="text-emerald-600 shrink-0" />
                <span>No pending seller applications.</span>
              </div>
            ) : (
              <div className="space-y-2.5">
                {pendingSellers.map((seller) => (
                  <div
                    key={seller.id}
                    className="p-3 bg-amber-50/60 border border-amber-200 rounded-xl space-y-2"
                  >
                    <div className="flex justify-between items-start gap-2">
                      <div>
                        <h4 className="font-bold text-xs text-gray-900">{seller.storeName}</h4>
                        <p className="text-[11px] text-gray-700">
                          Owner: {seller.ownerName} • +91 {seller.phone}
                        </p>
                        <p className="text-[10px] text-gray-500">
                          {seller.city}, {seller.state} ({seller.pincode})
                        </p>
                        {seller.upiId && (
                          <p className="text-[10px] text-gray-500 font-mono">UPI: {seller.upiId}</p>
                        )}
                      </div>
                      <span className="text-[10px] font-bold bg-amber-200 text-amber-900 px-2 py-0.5 rounded-full">
                        Pending KYC
                      </span>
                    </div>

                    {seller.kycDocumentPath && (
                      <button
                        type="button"
                        disabled={busyKey === `kyc-${seller.id}`}
                        onClick={() => handleViewKyc(seller.id, seller.kycDocumentPath!)}
                        className="text-[11px] font-bold text-[#1e3a8a] flex items-center gap-1 hover:underline"
                      >
                        <FileText size={12} />
                        <span>Inspect Uploaded KYC Document</span>
                      </button>
                    )}

                    <div className="flex gap-2 pt-1">
                      <button
                        disabled={busyKey !== null || !marketplaceWritesEnabled}
                        onClick={() =>
                          runAdminAction(
                            `approve-${seller.id}`,
                            () => approveSeller(seller.id),
                            `Approved ${seller.storeName}.`
                          )
                        }
                        className="flex-1 py-1.5 bg-emerald-600 hover:bg-emerald-700 text-white font-bold text-xs rounded-lg flex items-center justify-center gap-1 disabled:opacity-40"
                      >
                        <CheckCircle2 size={14} /> Approve Store
                      </button>
                      <button
                        disabled={busyKey !== null || !marketplaceWritesEnabled}
                        onClick={() =>
                          runAdminAction(
                            `reject-${seller.id}`,
                            () => rejectSeller(seller.id),
                            `Rejected ${seller.storeName}.`
                          )
                        }
                        className="py-1.5 px-3 bg-red-100 hover:bg-red-200 text-red-700 font-bold text-xs rounded-lg flex items-center justify-center gap-1 disabled:opacity-40"
                      >
                        <XCircle size={14} /> Reject
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            )}
          </div>

          {/* Existing Sellers Governance (Suspend / Reactivate / Commission) */}
          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
              <Store size={15} className="text-[#1e3a8a]" /> Verified & Reviewed Sellers ({reviewedSellers.length})
            </h3>

            {reviewedSellers.length === 0 ? (
              <p className="text-xs text-gray-500">No reviewed sellers yet.</p>
            ) : (
              <div className="space-y-2.5">
                {reviewedSellers.map((seller) => {
                  const commVal =
                    commissionInputs[seller.id] !== undefined
                      ? commissionInputs[seller.id]
                      : String(seller.commissionRate);
                  return (
                    <div
                      key={seller.id}
                      className="p-3 rounded-xl border border-gray-200 space-y-2 bg-gray-50/60"
                    >
                      <div className="flex justify-between items-start gap-2">
                        <div>
                          <div className="flex items-center gap-2">
                            <h4 className="font-bold text-xs text-gray-900">{seller.storeName}</h4>
                            <span
                              className={`text-[10px] font-bold px-2 py-0.5 rounded-full capitalize ${
                                seller.status === 'approved'
                                  ? 'bg-emerald-100 text-emerald-800'
                                  : seller.status === 'suspended'
                                  ? 'bg-red-100 text-red-700'
                                  : 'bg-gray-200 text-gray-700'
                              }`}
                            >
                              {seller.status}
                            </span>
                            {seller.isArchived && (
                              <span className="text-[10px] font-bold px-2 py-0.5 rounded-full bg-gray-800 text-white">
                                Archived
                              </span>
                            )}
                          </div>
                          <p className="text-[10px] text-gray-600">
                            {seller.ownerName} • {seller.city}, {seller.state}
                          </p>
                        </div>

                        {seller.kycDocumentPath && (
                          <button
                            type="button"
                            onClick={() => handleViewKyc(seller.id, seller.kycDocumentPath!)}
                            className="text-[10px] font-bold text-[#1e3a8a] hover:underline flex items-center gap-1"
                          >
                            <FileText size={11} /> KYC
                          </button>
                        )}
                      </div>

                      <div className="flex items-center justify-between gap-2 pt-1 border-t border-gray-200 flex-wrap">
                        <div className="flex items-center gap-1.5">
                          <Percent size={12} className="text-gray-500" />
                          <span className="text-[11px] text-gray-600">Commission:</span>
                          <input
                            type="number"
                            min={0}
                            max={100}
                            step={0.5}
                            value={commVal}
                            onChange={(e) =>
                              setCommissionInputs((prev) => ({
                                ...prev,
                                [seller.id]: e.target.value,
                              }))
                            }
                            className="w-14 text-xs px-1.5 py-0.5 border border-gray-300 rounded font-mono bg-white"
                          />
                          <button
                            disabled={busyKey !== null || !marketplaceWritesEnabled}
                            onClick={() =>
                              runAdminAction(
                                `comm-${seller.id}`,
                                () => updateSellerCommission(seller.id, Number(commVal)),
                                `Updated commission for ${seller.storeName} to ${commVal}%.`
                              )
                            }
                            className="px-2 py-0.5 bg-blue-100 text-[#1e3a8a] text-[10px] font-bold rounded hover:bg-blue-200 disabled:opacity-40"
                          >
                            Save %
                          </button>
                        </div>

                        <div className="flex gap-1.5">
                          {seller.status === 'approved' ? (
                            <button
                              disabled={busyKey !== null || !marketplaceWritesEnabled}
                              onClick={() =>
                                runAdminAction(
                                  `suspend-${seller.id}`,
                                  () => suspendSeller(seller.id),
                                  `Suspended ${seller.storeName}.`
                                )
                              }
                              className="px-2.5 py-1 bg-red-100 hover:bg-red-200 text-red-700 text-[10px] font-bold rounded flex items-center gap-1 disabled:opacity-40"
                            >
                              <Ban size={11} /> Suspend
                            </button>
                          ) : (
                            <button
                              disabled={busyKey !== null || !marketplaceWritesEnabled}
                              onClick={() =>
                                runAdminAction(
                                  `reactivate-${seller.id}`,
                                  () => approveSeller(seller.id),
                                  `Reactivated ${seller.storeName}.`
                                )
                              }
                              className="px-2.5 py-1 bg-emerald-600 hover:bg-emerald-700 text-white text-[10px] font-bold rounded flex items-center gap-1 disabled:opacity-40"
                            >
                              <CheckCircle2 size={11} /> Activate
                            </button>
                          )}
                          <button
                            disabled={busyKey !== null || !marketplaceWritesEnabled}
                            onClick={() =>
                              runAdminAction(
                                `arch-shop-${seller.id}`,
                                () => archiveSellerShop(seller.id, !seller.isArchived),
                                seller.isArchived
                                  ? `Restored ${seller.storeName}.`
                                  : `Archived ${seller.storeName}.`
                              )
                            }
                            className="px-2.5 py-1 bg-gray-200 hover:bg-gray-300 text-gray-800 text-[10px] font-bold rounded flex items-center gap-1 disabled:opacity-40"
                          >
                            {seller.isArchived ? <RotateCcw size={11} /> : <Archive size={11} />}
                            {seller.isArchived ? 'Restore' : 'Archive'}
                          </button>
                        </div>
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        </div>
      )}

      {/* TAB 2: CATALOG MODERATION & CATEGORIES CRUD */}
      {adminTab === 'catalog' && (
        <div className="space-y-4">
          {/* Categories Manager */}
          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
              <Layers size={15} className="text-[#1e3a8a]" /> Categories Management ({categories.length})
            </h3>

            <form
              onSubmit={(e) => {
                e.preventDefault();
                void runAdminAction(
                  'save-cat',
                  async () => {
                    await saveCategory({
                      id: catId,
                      name: catName,
                      slug: catSlug,
                      iconName: catIcon,
                      imageUrl: catImageUrl,
                    });
                    setCatId(undefined);
                    setCatName('');
                    setCatSlug('');
                    setCatImageUrl('');
                  },
                  'Category saved to Supabase.'
                );
              }}
              className="grid grid-cols-2 gap-2 p-3 bg-gray-50 rounded-xl border border-gray-200"
            >
              <input
                type="text"
                required
                placeholder="Category Name (e.g. Footwear)"
                value={catName}
                onChange={(e) => {
                  setCatName(e.target.value);
                  if (!catId) {
                    setCatSlug(e.target.value.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, ''));
                  }
                }}
                className="text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
              />
              <input
                type="text"
                required
                placeholder="Slug (e.g. footwear)"
                value={catSlug}
                onChange={(e) => setCatSlug(e.target.value)}
                className="text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg font-mono bg-white"
              />
              <input
                type="url"
                placeholder="Image URL (optional)"
                value={catImageUrl}
                onChange={(e) => setCatImageUrl(e.target.value)}
                className="col-span-2 text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
              />
              <div className="col-span-2 flex gap-2">
                <button
                  type="submit"
                  disabled={busyKey !== null || !marketplaceWritesEnabled}
                  className="flex-1 py-2 bg-[#1e3a8a] text-white text-xs font-bold rounded-lg flex items-center justify-center gap-1 disabled:opacity-40"
                >
                  <Plus size={13} /> {catId ? 'Update Category' : 'Add Category'}
                </button>
                {catId && (
                  <button
                    type="button"
                    onClick={() => {
                      setCatId(undefined);
                      setCatName('');
                      setCatSlug('');
                      setCatImageUrl('');
                    }}
                    className="px-3 py-2 bg-gray-200 text-gray-700 text-xs font-bold rounded-lg"
                  >
                    Cancel
                  </button>
                )}
              </div>
            </form>

            <div className="divide-y divide-gray-100">
              {categories.map((cat) => (
                <div key={cat.id} className="py-2 flex items-center justify-between text-xs">
                  <div>
                    <span className="font-bold text-gray-900">{cat.name}</span>
                    <span className="text-[10px] text-gray-500 ml-2 font-mono">/{cat.slug}</span>
                    <span className="text-[10px] text-blue-700 ml-2">({cat.itemCount} items)</span>
                  </div>
                  <div className="flex gap-1">
                    <button
                      onClick={() => {
                        setCatId(cat.id);
                        setCatName(cat.name);
                        setCatSlug(cat.slug);
                        setCatIcon(cat.iconName);
                        setCatImageUrl(cat.imageUrl);
                      }}
                      className="p-1 text-gray-500 hover:text-[#1e3a8a]"
                      title="Edit Category"
                    >
                      <Edit3 size={14} />
                    </button>
                    <button
                      disabled={busyKey !== null || !marketplaceWritesEnabled}
                      onClick={() =>
                        runAdminAction(
                          `del-cat-${cat.id}`,
                          () => deleteCategory(cat.id),
                          `Deleted category ${cat.name}.`
                        )
                      }
                      className="p-1 text-gray-400 hover:text-red-600 disabled:opacity-40"
                      title="Delete Category"
                    >
                      <Trash2 size={14} />
                    </button>
                  </div>
                </div>
              ))}
            </div>
          </div>

          {/* Product Moderation */}
          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider">
              Product Moderation ({products.length})
            </h3>
            {products.length === 0 ? (
              <p className="text-xs text-gray-500">No products in database.</p>
            ) : (
              <div className="space-y-2">
                {products.map((p) => (
                  <div key={p.id} className="p-2.5 border border-gray-200 rounded-xl space-y-2">
                    <div className="flex items-center justify-between gap-2">
                      <div className="min-w-0">
                        <div className="flex items-center gap-1.5">
                          <p className="text-xs font-bold text-gray-900 truncate">{p.title}</p>
                          {p.isArchived && (
                            <span className="text-[9px] font-bold px-1.5 py-0.2 rounded bg-gray-200 text-gray-700">
                              Archived
                            </span>
                          )}
                        </div>
                        <p className="text-[10px] text-gray-500">
                          {p.sellerName} • ₹{p.price.toLocaleString('en-IN')} • Stock: {p.stock}
                        </p>
                      </div>
                      <button
                        disabled={busyKey !== null || !marketplaceWritesEnabled}
                        onClick={() =>
                          runAdminAction(
                            `arch-prod-${p.id}`,
                            () => archiveProduct(p.id, !p.isArchived),
                            p.isArchived
                              ? `Restored "${p.title}" to public catalog.`
                              : `Archived "${p.title}" from public catalog.`
                          )
                        }
                        className="p-1.5 text-gray-500 hover:text-amber-700 rounded disabled:opacity-40"
                        title={p.isArchived ? 'Restore Product' : 'Archive Product'}
                      >
                        {p.isArchived ? <RotateCcw size={14} /> : <Archive size={14} />}
                      </button>
                    </div>

                    <div className="flex items-center justify-between gap-2 pt-1.5 border-t border-gray-100 text-[11px]">
                      <select
                        value={p.badge || ''}
                        disabled={busyKey !== null || !marketplaceWritesEnabled}
                        onChange={(e) =>
                          runAdminAction(
                            `badge-${p.id}`,
                            () => moderateProduct(p.id, { badge: e.target.value || null }),
                            `Updated badge on "${p.title}".`
                          )
                        }
                        className="text-[11px] px-2 py-1 border border-gray-300 rounded bg-white disabled:opacity-40"
                      >
                        <option value="">No Badge</option>
                        <option value="SARVEX Assured">SARVEX Assured</option>
                        <option value="Bestseller">Bestseller</option>
                        <option value="Top Rated">Top Rated</option>
                        <option value="Deal of the Day">Deal of the Day</option>
                      </select>

                      <button
                        disabled={busyKey !== null || !marketplaceWritesEnabled}
                        onClick={() =>
                          runAdminAction(
                            `feat-${p.id}`,
                            () => moderateProduct(p.id, { isFeatured: !p.isFeatured }),
                            `${!p.isFeatured ? 'Featured' : 'Unfeatured'} "${p.title}".`
                          )
                        }
                        className={`px-2.5 py-1 rounded font-bold disabled:opacity-40 ${
                          p.isFeatured
                            ? 'bg-orange-100 text-orange-800 border border-orange-300'
                            : 'bg-gray-100 text-gray-600'
                        }`}
                      >
                        {p.isFeatured ? '★ Featured' : 'Mark Featured'}
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            )}
          </div>
        </div>
      )}

      {/* TAB 3: BANNERS */}
      {adminTab === 'banners' && (
        <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
          <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
            <ImageIcon size={15} className="text-[#f97316]" /> Home Carousel Banners ({banners.length})
          </h3>

          <form
            onSubmit={(e) => {
              e.preventDefault();
              void runAdminAction(
                'save-banner',
                async () => {
                  await saveBanner({
                    id: bannerId,
                    tag: bannerTag,
                    title: bannerTitle,
                    subtitle: bannerSubtitle,
                    featureText: bannerFeature,
                    ctaText: bannerCtaText,
                    ctaAction: bannerCtaAction,
                    ctaCategory: bannerCtaCategory,
                    theme: bannerTheme,
                    sortOrder: bannerSortOrder,
                    isActive: bannerIsActive,
                  });
                  setBannerId(undefined);
                  setBannerTitle('');
                  setBannerSubtitle('');
                  setBannerFeature('');
                },
                'Marketplace banner saved.'
              );
            }}
            className="p-3 bg-gray-50 rounded-xl border border-gray-200 space-y-2"
          >
            <div className="grid grid-cols-2 gap-2">
              <input
                type="text"
                required
                placeholder="Tag (e.g. SALE)"
                value={bannerTag}
                onChange={(e) => setBannerTag(e.target.value)}
                className="text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
              />
              <select
                value={bannerTheme}
                onChange={(e) => setBannerTheme(e.target.value as BannerTheme)}
                className="text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
              >
                <option value="blue">Blue Theme</option>
                <option value="orange">Orange Theme</option>
                <option value="dark">Dark Slate</option>
                <option value="emerald">Emerald Theme</option>
              </select>
            </div>

            <input
              type="text"
              required
              placeholder="Headline Title *"
              value={bannerTitle}
              onChange={(e) => setBannerTitle(e.target.value)}
              className="w-full text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
            />
            <input
              type="text"
              required
              placeholder="Subtitle *"
              value={bannerSubtitle}
              onChange={(e) => setBannerSubtitle(e.target.value)}
              className="w-full text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
            />
            <div className="grid grid-cols-3 gap-2">
              <input
                type="text"
                required
                placeholder="Button Text"
                value={bannerCtaText}
                onChange={(e) => setBannerCtaText(e.target.value)}
                className="text-xs px-2 py-1.5 border border-gray-300 rounded-lg bg-white"
              />
              <select
                value={bannerCtaAction}
                onChange={(e) => setBannerCtaAction(e.target.value as BannerCtaAction)}
                className="text-xs px-2 py-1.5 border border-gray-300 rounded-lg bg-white"
              >
                <option value="explore">Explore Feed</option>
                <option value="category">Open Category</option>
                <option value="register_seller">Seller Portal</option>
              </select>
              <input
                type="number"
                min={0}
                value={bannerSortOrder}
                onChange={(e) => setBannerSortOrder(Number(e.target.value || 0))}
                placeholder="Order"
                className="text-xs px-2 py-1.5 border border-gray-300 rounded-lg bg-white font-mono"
              />
            </div>

            {bannerCtaAction === 'category' && (
              <select
                value={bannerCtaCategory}
                onChange={(e) => setBannerCtaCategory(e.target.value)}
                className="w-full text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
              >
                <option value="">Select Category Slug</option>
                {categories.map((c) => (
                  <option key={c.id} value={c.slug}>
                    {c.name} ({c.slug})
                  </option>
                ))}
              </select>
            )}

            <div className="flex items-center justify-between pt-1">
              <label className="flex items-center gap-1.5 text-xs font-semibold text-gray-700">
                <input
                  type="checkbox"
                  checked={bannerIsActive}
                  onChange={(e) => setBannerIsActive(e.target.checked)}
                />
                <span>Active on Home Carousel</span>
              </label>
              <button
                type="submit"
                disabled={busyKey !== null || !marketplaceWritesEnabled}
                className="px-4 py-1.5 bg-[#1e3a8a] text-white text-xs font-bold rounded-lg disabled:opacity-40"
              >
                {bannerId ? 'Update Banner' : 'Publish Banner'}
              </button>
            </div>
          </form>

          {banners.length === 0 ? (
            <p className="text-xs text-gray-500">No custom banners stored yet.</p>
          ) : (
            <div className="space-y-2">
              {banners.map((b) => (
                <div key={b.id} className="p-2.5 border border-gray-200 rounded-lg flex items-center justify-between text-xs">
                  <div>
                    <div className="flex items-center gap-1.5">
                      <span className="font-bold text-gray-900">{b.title}</span>
                      <span className={`text-[10px] px-1.5 py-0.2 rounded font-bold ${b.isActive ? 'bg-emerald-100 text-emerald-800' : 'bg-gray-200 text-gray-600'}`}>
                        {b.isActive ? 'Active' : 'Hidden'}
                      </span>
                    </div>
                    <p className="text-[10px] text-gray-500">{b.subtitle}</p>
                  </div>
                  <div className="flex items-center gap-1">
                    <button
                      onClick={() => {
                        setBannerId(b.id);
                        setBannerTag(b.tag);
                        setBannerTitle(b.title);
                        setBannerSubtitle(b.subtitle);
                        setBannerFeature(b.featureText || '');
                        setBannerCtaText(b.ctaText);
                        setBannerCtaAction(b.ctaAction);
                        setBannerCtaCategory(b.ctaCategory || '');
                        setBannerTheme(b.theme);
                        setBannerSortOrder(b.sortOrder);
                        setBannerIsActive(b.isActive);
                      }}
                      className="p-1 text-gray-500 hover:text-[#1e3a8a]"
                    >
                      <Edit3 size={14} />
                    </button>
                    <button
                      disabled={busyKey !== null || !marketplaceWritesEnabled}
                      onClick={() =>
                        runAdminAction(
                          `del-banner-${b.id}`,
                          () => deleteBanner(b.id),
                          'Banner deleted.'
                        )
                      }
                      className="p-1 text-gray-400 hover:text-red-600 disabled:opacity-40"
                    >
                      <Trash2 size={14} />
                    </button>
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      )}

      {/* TAB 4: ORDERS */}
      {adminTab === 'orders' && (
        <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
          <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-2">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
              <Package size={15} className="text-[#1e3a8a]" /> Central Order Supervision ({orders.length})
            </h3>
            <div className="flex items-center gap-1 overflow-x-auto no-scrollbar pb-1 text-[11px]">
              {(['all', 'placed', 'confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered', 'cancelled'] as const).map(
                (st) => (
                  <button
                    key={st}
                    onClick={() => setOrderFilter(st)}
                    className={`px-2 py-0.5 rounded-md font-semibold whitespace-nowrap transition ${
                      orderFilter === st
                        ? 'bg-[#1e3a8a] text-white'
                        : 'bg-gray-100 text-gray-600 hover:bg-gray-200'
                    }`}
                  >
                    {st === 'all' ? 'All' : st.replace(/_/g, ' ')}
                  </button>
                )
              )}
            </div>
          </div>

          {filteredOrders.length === 0 ? (
            <p className="text-xs text-gray-500 py-6 text-center">No orders matching filter.</p>
          ) : (
            <div className="divide-y divide-gray-100 space-y-2">
              {filteredOrders.map((ord) => {
                const isQuarantined =
                  ord.financialReconciliationStatus === 'quarantined_legacy_mismatch';
                const hasDeliveredItem = ord.items.some((i) => i.itemStatus === 'delivered');
                const codPayable = Number(
                  ord.activeTotalAmount ?? (ord.status === 'cancelled' ? 0 : ord.totalAmount)
                );
                return (
                  <div key={ord.id} className="pt-2.5 space-y-2">
                    <div className="flex justify-between items-start text-xs">
                      <div>
                        <div className="flex items-center gap-2 flex-wrap">
                          <span className="font-mono font-bold text-[#1e3a8a]">#{ord.id}</span>
                          <span
                            className={`text-[10px] font-bold px-1.5 py-0.2 rounded-full uppercase ${
                              ord.status === 'cancelled'
                                ? 'bg-red-100 text-red-700'
                                : ord.status === 'delivered'
                                ? 'bg-emerald-100 text-emerald-800'
                                : 'bg-blue-100 text-blue-800'
                            }`}
                          >
                            {ord.status.replace(/_/g, ' ')}
                          </span>
                          {isQuarantined && (
                            <span className="text-[10px] font-bold px-1.5 py-0.2 rounded-full bg-red-600 text-white">
                              Quarantined
                            </span>
                          )}
                        </div>
                        <p className="text-[11px] text-gray-700 mt-0.5">
                          <strong>{ord.customerName}</strong> ({ord.city}, {ord.pincode})
                        </p>
                      </div>
                      <div className="text-right">
                        <span className="font-black text-gray-900 block">
                          COD Due: ₹{codPayable.toLocaleString('en-IN')}
                        </span>
                        <span className="text-[10px] text-gray-500 block">
                          Orig: ₹{ord.totalAmount.toLocaleString('en-IN')}
                        </span>
                        <button
                          onClick={() => onViewOrder(ord)}
                          className="text-[11px] text-[#1e3a8a] hover:underline font-bold flex items-center gap-0.5 ml-auto"
                        >
                          <Eye size={12} /> Details
                        </button>
                      </div>
                    </div>

                    {isQuarantined ? (
                      <div className="p-2 bg-red-50 border border-red-200 rounded-lg text-[10px] text-red-800 font-semibold">
                        Quarantined legacy mismatch: Requires DBA reconciliation before transitions or cancellation.
                      </div>
                    ) : (
                      ord.status !== 'cancelled' &&
                      ord.status !== 'delivered' && (
                        <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar pb-1">
                          <span className="text-[10px] text-gray-400">Set:</span>
                          {(['placed', 'confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered'] as OrderStatus[]).map(
                            (statusOption) => (
                              <button
                                key={statusOption}
                                disabled={busyKey !== null || !marketplaceWritesEnabled}
                                onClick={() =>
                                  runAdminAction(
                                    `ord-${ord.id}-${statusOption}`,
                                    () => updateOrderStatus(ord.id, statusOption),
                                    `Order #${ord.id} updated to ${statusOption.replace(/_/g, ' ')}.`
                                  )
                                }
                                className={`text-[10px] px-2 py-0.5 rounded border whitespace-nowrap disabled:opacity-40 ${
                                  ord.status === statusOption
                                    ? 'bg-blue-600 text-white font-bold border-blue-600'
                                    : 'bg-gray-50 text-gray-600 border-gray-200 hover:bg-gray-100'
                                }`}
                              >
                                {statusOption.replace(/_/g, ' ')}
                              </button>
                            )
                          )}
                          {!hasDeliveredItem && (
                            <button
                              disabled={busyKey !== null || !marketplaceWritesEnabled}
                              onClick={() =>
                                runAdminAction(
                                  `cancel-${ord.id}`,
                                  () => cancelOrder(ord.id),
                                  `Order #${ord.id} cancelled & stock restored.`
                                )
                              }
                              className="text-[10px] px-2 py-0.5 rounded border border-red-200 bg-red-50 text-red-700 font-bold whitespace-nowrap disabled:opacity-40"
                            >
                              Cancel & Restock
                            </button>
                          )}
                        </div>
                      )
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </div>
      )}

      {/* TAB 5: SELLER PAYOUTS & REAL DB REPORTS */}
      {adminTab === 'payouts' && (
        <div className="space-y-4">
          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-3 shadow-xs">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
              <Wallet size={15} className="text-[#1e3a8a]" /> Seller Settlement Summary (Delivered Orders)
            </h3>

            {sellerFinancialSummaries.length === 0 ? (
              <p className="text-xs text-gray-500">No approved/suspended seller stores found.</p>
            ) : (
              <div className="space-y-2.5">
                {sellerFinancialSummaries.map(
                  ({ seller, deliveredGross, deliveredCommission, deliveredNet, recordedTotal, pendingSettlement }) => (
                    <div key={seller.id} className="p-3 rounded-xl border border-gray-200 space-y-2 bg-gray-50/50 text-xs">
                      <div className="flex justify-between items-start">
                        <div>
                          <h4 className="font-bold text-gray-900">{seller.storeName}</h4>
                          <p className="text-[10px] text-gray-500">
                            Commission: {seller.commissionRate}% • UPI: {seller.upiId || 'N/A'}
                          </p>
                        </div>
                        <span className="font-black text-emerald-700">
                          Due: ₹{pendingSettlement.toLocaleString('en-IN')}
                        </span>
                      </div>

                      <div className="grid grid-cols-3 gap-1.5 text-[10px] bg-white p-2 rounded-lg border border-gray-100">
                        <div>
                          <span className="text-gray-500 block">Delivered Gross</span>
                          <strong>₹{deliveredGross.toLocaleString('en-IN')}</strong>
                        </div>
                        <div>
                          <span className="text-gray-500 block">Platform Fee</span>
                          <strong>₹{deliveredCommission.toLocaleString('en-IN')}</strong>
                        </div>
                        <div>
                          <span className="text-gray-500 block">Net / Recorded</span>
                          <strong>
                            ₹{deliveredNet.toLocaleString('en-IN')} / ₹{recordedTotal.toLocaleString('en-IN')}
                          </strong>
                        </div>
                      </div>

                      {pendingSettlement > 0 && (
                        <div className="flex gap-2">
                          <input
                            type="text"
                            placeholder="UTR / Payout reference note"
                            value={payoutNotes[seller.id] || ''}
                            onChange={(e) =>
                              setPayoutNotes((prev) => ({ ...prev, [seller.id]: e.target.value }))
                            }
                            className="flex-1 text-xs px-2.5 py-1.5 border border-gray-300 rounded-lg bg-white"
                          />
                          <button
                            disabled={busyKey !== null || !marketplaceWritesEnabled}
                            onClick={() =>
                              runAdminAction(
                                `pay-${seller.id}`,
                                () =>
                                  recordSellerPayout({
                                    sellerShopId: seller.id,
                                    grossAmount: deliveredGross,
                                    commissionAmount: deliveredCommission,
                                    payoutStatus: 'settled',
                                    referenceNote: payoutNotes[seller.id] || 'Manual settlement',
                                  }),
                                `Recorded settled payout for ${seller.storeName}.`
                              )
                            }
                            className="px-3 py-1.5 bg-emerald-600 text-white text-[11px] font-bold rounded-lg disabled:opacity-40"
                          >
                            Record Settled
                          </button>
                        </div>
                      )}
                    </div>
                  )
                )}
              </div>
            )}
          </div>

          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-2.5 shadow-xs">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider">
              Payout Ledger Records ({sellerPayouts.length})
            </h3>
            {sellerPayouts.length === 0 ? (
              <p className="text-xs text-gray-500">No payouts recorded in database yet.</p>
            ) : (
              sellerPayouts.map((p) => {
                const shop = sellers.find((s) => s.id === p.sellerShopId);
                return (
                  <div key={p.id} className="p-2.5 border border-gray-200 rounded-lg flex items-center justify-between gap-2 text-xs">
                    <div>
                      <p className="font-bold text-gray-900">
                        {shop?.storeName || p.sellerShopId.slice(0, 8)} • Net ₹{p.netPayable.toLocaleString('en-IN')}
                      </p>
                      <p className="text-[10px] text-gray-500">
                        {p.referenceNote || 'No reference note'} • {new Date(p.createdAt).toLocaleDateString('en-IN')}
                      </p>
                    </div>
                    <select
                      value={p.payoutStatus}
                      disabled={busyKey !== null || !marketplaceWritesEnabled}
                      onChange={(e) =>
                        runAdminAction(
                          `pstat-${p.id}`,
                          () => updatePayoutStatus(p.id, e.target.value as PayoutStatus),
                          'Payout status updated.'
                        )
                      }
                      className="text-[11px] px-2 py-1 border border-gray-300 rounded bg-white disabled:opacity-40"
                    >
                      <option value="pending">Pending</option>
                      <option value="processing">Processing</option>
                      <option value="settled">Settled</option>
                      <option value="failed">Failed</option>
                    </select>
                  </div>
                );
              })
            )}
          </div>
        </div>
      )}

      {/* TAB 6: CUSTOMERS & APPEND-ONLY AUDIT LOGS */}
      {adminTab === 'audit' && (
        <div className="space-y-4">
          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-2.5 shadow-xs">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
              <Users size={15} className="text-[#1e3a8a]" /> Registered Users ({customerDirectory.length})
            </h3>
            {customerDirectory.length === 0 ? (
              <p className="text-xs text-gray-500">No customer profiles synced.</p>
            ) : (
              <div className="divide-y divide-gray-100 max-h-64 overflow-y-auto">
                {customerDirectory.map((c) => (
                  <div key={c.id} className="py-2 flex items-center justify-between text-xs">
                    <div>
                      <p className="font-bold text-gray-900">{c.displayName}</p>
                      <p className="text-[10px] text-gray-500">
                        {c.email} {c.phone ? `• +91 ${c.phone}` : ''}
                      </p>
                    </div>
                    <span className="text-[10px] font-bold px-2 py-0.5 rounded-full capitalize bg-blue-50 text-[#1e3a8a]">
                      {c.accountRole}
                    </span>
                  </div>
                ))}
              </div>
            )}
          </div>

          <div className="bg-white rounded-xl border border-gray-200 p-4 space-y-2.5 shadow-xs">
            <h3 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
              <History size={15} className="text-[#f97316]" /> Append-Only Admin Audit Logs ({auditLogs.length})
            </h3>
            {auditLogs.length === 0 ? (
              <p className="text-xs text-gray-500">No governance actions recorded yet.</p>
            ) : (
              <div className="space-y-2 max-h-80 overflow-y-auto">
                {auditLogs.map((log) => (
                  <div key={log.id} className="p-2.5 bg-gray-50 rounded-lg border border-gray-200 text-xs">
                    <div className="flex items-center justify-between">
                      <span className="font-mono font-bold text-[#1e3a8a]">{log.action}</span>
                      <span className="text-[10px] text-gray-400">
                        {new Date(log.createdAt).toLocaleString('en-IN')}
                      </span>
                    </div>
                    <p className="text-[10px] text-gray-600 mt-0.5">
                      Table: <strong>{log.targetTable}</strong>
                      {log.targetId ? ` • ID: ${log.targetId.slice(0, 8)}...` : ''}
                    </p>
                  </div>
                ))}
              </div>
            )}
          </div>
        </div>
      )}

      {/* KYC Inline Preview Modal */}
      {kycPreviewUrl && (
        <div className="fixed inset-0 z-50 bg-black/70 flex items-center justify-center p-4">
          <div className="bg-white rounded-2xl w-full max-w-md overflow-hidden shadow-2xl">
            <div className="px-4 py-3 bg-[#1e3a8a] text-white flex items-center justify-between">
              <span className="text-xs font-bold">Seller KYC Inspection (Signed 5m Link)</span>
              <button
                onClick={() => setKycPreviewUrl(null)}
                className="p-1 hover:bg-blue-800 rounded-full"
              >
                <X size={16} />
              </button>
            </div>
            <div className="p-3 space-y-3">
              <iframe
                src={kycPreviewUrl}
                title="Seller KYC Verification"
                className="w-full h-80 border border-gray-200 rounded-lg bg-gray-50"
              />
              <div className="flex items-center justify-between text-xs">
                <a
                  href={kycPreviewUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="text-[#1e3a8a] font-bold underline"
                >
                  Open in Document Viewer
                </a>
                <button
                  onClick={() => setKycPreviewUrl(null)}
                  className="px-3 py-1.5 bg-gray-100 text-gray-800 font-bold rounded-lg"
                >
                  Close
                </button>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

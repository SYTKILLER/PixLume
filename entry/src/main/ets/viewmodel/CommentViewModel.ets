import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { pixiv } from '../services/PixivService';
import { PixivComment } from '../services/PixivTypes';

const logger = createLogger('CommentViewModel');

@ObservedV2
export class CommentViewModel {
  // 需要评论的作品 ID
  private targetId: number = -1;
  private type: 'illust' | 'novel' = 'illust';

  // 评论列表数据
  @Trace comments: PixivComment[] = [];

  // 分页 URL
  @Trace nextUrl: string | null = null;

  // 加载状态
  @Trace isLoading: boolean = false;
  @Trace isFetchingMore: boolean = false;

  // 回复目标（为 null 表示直接评论作品）
  @Trace replyTarget: PixivComment | null = null;

  // 输入框内容
  @Trace inputText: string = '';

  /**
   * 初始化，加载第一页评论
   */
  async init(type: 'illust' | 'novel', targetId: number) {
    this.comments = [];
    this.nextUrl = null;
    this.type = type;
    this.targetId = targetId;
    this.fetchComments(true);
  }

  /**
   * 获取评论
   * @param isRefresh 是否是下拉刷新
   */
  async fetchComments(isRefresh: boolean) {
    if (this.isLoading || this.isFetchingMore) return;

    if (isRefresh) {
      this.isLoading = true;
      this.nextUrl = null;
    } else {
      this.isFetchingMore = true;
    }

    try {
      const res = await pixiv.getComments(
        this.type,
        this.targetId,
        isRefresh ? undefined : this.nextUrl ?? undefined
      );

      if (isRefresh) {
        this.comments = res.comments || [];
      } else {
        const existingIds = new Set(this.comments.map(c => c.id));
        const unique = (res.comments || []).filter(c => !existingIds.has(c.id));
        this.comments = [...this.comments, ...unique];
      }
      this.nextUrl = res.next_url;
    } catch (e) {
      logger.error('fetchComments error:', e);
    } finally {
      this.isLoading = false;
      this.isFetchingMore = false;
    }
  }

  private cloneComment(
    src: PixivComment,
    replies: PixivComment[] | undefined,
    repliesNextUrl: string | null | undefined,
    hasReplies: boolean | undefined,
    isLoadingReplies: boolean
  ): PixivComment {
    const copy: PixivComment = {
      id: src.id,
      comment: src.comment,
      date: src.date,
      user: src.user,
      stamp: src.stamp,
      parent_comment: src.parent_comment,
      has_replies: hasReplies,
      replies: replies,
      repliesNextUrl: repliesNextUrl,
      isLoadingReplies: isLoadingReplies
    };
    return copy;
  }

  /**
   * 获取子评论 (楼中楼)
   * @param commentId 父评论 ID
   */
  async fetchCommentReplies(commentId: number) {
    const idx = this.comments.findIndex(c => c.id === commentId);
    if (idx < 0) return;
    const target = this.comments[idx];
    if (target.isLoadingReplies) return;

    const existingReplies = target.replies ? [...target.replies] : [];
    const cursor = target.repliesNextUrl ?? undefined;

    // 通过替换元素引用确保 ArkUI V2 观察到状态变化
    this.comments[idx] = this.cloneComment(target, existingReplies, target.repliesNextUrl, target.has_replies, true);
    this.comments = [...this.comments];

    try {
      const res = await pixiv.getCommentReplies(this.type, commentId, cursor);
      const latestIdx = this.comments.findIndex(c => c.id === commentId);
      if (latestIdx < 0) return;
      const latest = this.comments[latestIdx];
      const currentReplies = latest.replies ? [...latest.replies] : [];
      const seenIds = new Set(currentReplies.map(r => r.id));
      const appended = (res.comments || []).filter(r => !seenIds.has(r.id));
      this.comments[latestIdx] = this.cloneComment(
        latest,
        [...currentReplies, ...appended],
        res.next_url || null,
        true,
        false
      );
      this.comments = [...this.comments];
    } catch (e) {
      logger.error('fetchCommentReplies error:', e);
      const latestIdx = this.comments.findIndex(c => c.id === commentId);
      if (latestIdx >= 0) {
        const latest = this.comments[latestIdx];
        this.comments[latestIdx] = this.cloneComment(
          latest,
          latest.replies,
          latest.repliesNextUrl,
          latest.has_replies,
          false
        );
        this.comments = [...this.comments];
      }
    }
  }

  /**
   * 发送评论/回复
   */
  async sendComment() {
    if (this.inputText.trim().length === 0) return;

    try {
      const parentId = this.replyTarget?.id;
      // ✅ 调用合并后的接口
      await pixiv.addComment(this.type, this.targetId, this.inputText, parentId);

      this.inputText = '';
      this.replyTarget = null;
      // 发送成功后刷新列表
      this.fetchComments(true);
    } catch (e) {
      logger.error('sendComment error:', e);
    }
  }

  /**
   * 设置回复目标
   */
  setReplyTarget(comment: PixivComment) {
    this.replyTarget = comment;
  }

  /**
   * 取消回复
   */
  cancelReply() {
    this.replyTarget = null;
  }

}
